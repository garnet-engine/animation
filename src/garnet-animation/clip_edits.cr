require "./property_clip"

module Garnet::Animation
  # A keyframe of a `PropertyClip`, by its track path and time.
  record KeyRef, path : String, time : Float64 do
    def to_json_any : JSON::Any
      JSON::Any.new({"path" => JSON::Any.new(path), "time" => JSON::Any.new(time)})
    end

    def self.from_json_any(node : JSON::Any) : self
      obj = node.as_h? || raise ArgumentError.new("A key reference must be an object with path and time")
      path = obj["path"]?.try(&.as_s?) || raise ArgumentError.new("A key reference needs a path")
      time = obj["time"]?.try { |raw| raw.as_f? || raw.as_i64?.try(&.to_f64) } || raise ArgumentError.new("A key reference needs a time")
      new(path, time)
    end
  end

  # Keyframe edits on a `PropertyClip`, shared by editors (dopesheets, curve
  # editors, sequencers) and the document operations that store them. Each
  # returns a new clip and leaves the given one alone; an edit that can't
  # apply raises `ArgumentError`, so callers can run a batch atomically.
  module ClipEdits
    extend self

    # Adds *frame* to track *path*, replacing a key at the same time, and
    # creates the track when the clip doesn't have it.
    def set_keyframe(clip : PropertyClip, path : String, frame : PropertyKeyframe) : PropertyClip
      track = clip.track?(path)
      frames = track ? track.keyframes.reject { |key| same_time?(key.time, frame.time) } : [] of PropertyKeyframe
      replace_track(clip, path, frames << frame)
    end

    # Removes the keys *refs* name. A track left with no keys is removed.
    # Raises for a key the clip doesn't have.
    def remove_keys(clip : PropertyClip, refs : Enumerable(KeyRef)) : PropertyClip
      require_keys(clip, refs)
      tracks = clip.tracks.compact_map do |track|
        kept = track.keyframes.reject { |frame| refs.any? { |ref| ref.path == track.path && same_time?(ref.time, frame.time) } }
        next track if kept.size == track.keyframes.size
        PropertyTrack.new(track.path, kept) unless kept.empty?
      end
      clip.with(tracks: tracks)
    end

    # Moves the keys *refs* name by *offset* seconds. A moved key replaces
    # an unmoved key it lands on. Raises if a key would go before zero.
    def move_keys(clip : PropertyClip, refs : Enumerable(KeyRef), offset : Float64) : PropertyClip
      retime(clip, refs) { |time| time + offset }
    end

    # Scales the times of the keys *refs* name by *factor* around *pivot*
    # (a positive factor keeps their order).
    def scale_keys(clip : PropertyClip, refs : Enumerable(KeyRef), factor : Float64, pivot : Float64 = 0.0) : PropertyClip
      raise ArgumentError.new("Key scale factor must be positive") unless factor.finite? && factor > 0
      retime(clip, refs) { |time| pivot + (time - pivot) * factor }
    end

    # Distinct times move together, preserving alignment between tracks.
    def arrange(clip : PropertyClip, refs : Enumerable(KeyRef), mode : String) : PropertyClip
      times = refs.map(&.time).uniq!.sort!
      return clip if times.size < 2
      destinations = case mode
                     when "reverse" then times.map { |time| times.first + (times.last - time) }
                     when "distribute"
                       times.map_with_index { |_, index| times.first + (times.last - times.first) * index / (times.size - 1) }
                     else raise ArgumentError.new("Unknown timing mode #{mode}")
                     end
      mapping = times.zip(destinations).to_h
      retime(clip, refs) { |time| mapping[time]? || mapping[times.find { |stamp| same_time?(stamp, time) } || raise ArgumentError.new("Missing key")] }
    end

    # One time splice for every track, marker and event boundary. Removing
    # a time interval drops points inside it and contracts overlapping windows.
    def splice(clip : PropertyClip, at : Float64, delta : Float64) : PropertyClip
      raise ArgumentError.new("Invalid splice") unless delta.finite? && 0 <= at <= clip.duration && at - delta <= clip.duration
      raise ArgumentError.new("Retime sprite exposures directly") if clip.sprite
      endpoint = at + {-delta, 0.0}.max
      shift = ->(time : Float64) { time < at ? time : {at, time + delta}.max }
      tracks = clip.tracks.map do |track|
        frames = track.keyframes.reject { |key| at <= key.time < endpoint }
        raise ArgumentError.new("Splice would empty #{track.path}") if frames.empty?
        PropertyTrack.new(track.path, frames.map { |key| key.copy_with(time: shift.call(key.time)) })
      end
      markers = clip.markers.reject { |mark| at <= mark.time < endpoint }.map { |mark| mark.copy_with(time: shift.call(mark.time)) }
      events = clip.events.compact_map do |event|
        finish = event.time + event.duration
        next if at <= event.time < endpoint && finish <= endpoint
        start = shift.call(event.time)
        event.copy_with(time: start, duration: shift.call(finish) - start)
      end
      clip.with(duration: clip.duration + delta, tracks: tracks, markers: markers, events: events)
    end

    def transform_values(clip : PropertyClip, refs : Enumerable(KeyRef), scale : Float64, offset : Float64) : PropertyClip
      edit_keys(clip, refs) do |key, track|
        raise ArgumentError.new("Cannot transform held values") if track.held?
        slopes = key.tangents.try(&.map { |tangent| tangent.copy_with(in_slope: tangent.in_slope * scale, out_slope: tangent.out_slope * scale) })
        key.copy_with(values: key.values.map { |value| value * scale + offset }, tangents: slopes)
      end
    end

    # Sets the easing of the keys *refs* name (`"linear"`, `"hold"`,
    # `"curve"`, a named `Ease`, or `"bezier"` with *control*).
    def set_easing(clip : PropertyClip, refs : Enumerable(KeyRef), easing : String, control : Array(Float64)? = nil) : PropertyClip
      raise ArgumentError.new("Bezier easing needs four control values") if easing == "bezier" && control.try(&.size) != 4
      edit_keys(clip, refs) do |frame, _track|
        frame.copy_with(easing: easing, control: easing == "bezier" ? control : nil)
      end
    end

    # Sets the tangent mode of the keys *refs* name, for value *component*
    # or all of them. Keys whose easing was a named ease or `"bezier"`
    # become `"curve"` keys first, keeping their shape. `Aligned` and
    # `Free` keep the slopes the curve had, unless *in_slope* or
    # *out_slope* (and *in_weight*, *out_weight*) say otherwise; `Aligned`
    # makes both sides equal to the out slope.
    def set_tangents(clip : PropertyClip, refs : Enumerable(KeyRef), mode : TangentMode, *,
                     component : Int32? = nil, in_slope : Float64? = nil, out_slope : Float64? = nil,
                     in_weight : Float64? = nil, out_weight : Float64? = nil) : PropertyClip
      clip = bake_legacy(clip, refs)
      edit_keys(clip, refs) do |frame, track|
        index = track.keyframes.index! { |key| same_time?(key.time, frame.time) }
        tangents = Array(KeyTangent).new(track.arity) { |part| frame.tangent(part) }
        (component ? [component] : (0...track.arity).to_a).each do |part|
          raise ArgumentError.new("Track #{track.path} has no component #{part}") unless 0 <= part < track.arity
          curve = track.channel(part)
          current = tangents[part]
          outgoing = out_slope || curve.out_slope(index)
          incoming = mode.aligned? ? outgoing : (in_slope || curve.in_slope(index))
          tangent = KeyTangent.new(mode, incoming, outgoing, in_weight || current.in_weight, out_weight || current.out_weight)
          tangent.check
          tangents[part] = tangent
        end
        frame.copy_with(tangents: tangents)
      end
    end

    # Subdivide at the largest component error until the retained polyline
    # is within tolerance at every original sample, including removed ones.
    def reduce_linear(frames : Array(PropertyKeyframe), tolerance : Float64) : Array(PropertyKeyframe)
      raise ArgumentError.new("Invalid tolerance") unless tolerance.finite? && tolerance >= 0
      return frames.dup if frames.size < 3
      raise ArgumentError.new("Expected linear samples") unless frames.all? { |frame| frame.easing == "linear" && !frame.literal }
      keep = Array(Bool).new(frames.size, false)
      keep[0] = keep[-1] = true
      stack = [{0, frames.size - 1}]
      while pair = stack.pop?
        left, right = pair
        first, last = frames[left], frames[right]
        worst = tolerance
        split = left
        (left + 1...right).each do |index|
          frame = frames[index]
          alpha = (frame.time - first.time) / (last.time - first.time)
          frame.values.each_with_index do |value, i|
            error = (value - first.values[i] - alpha * (last.values[i] - first.values[i])).abs
            if error > worst
              worst = error
              split = index
            end
          end
        end
        next if split == left
        keep[split] = true
        stack << {left, split} << {split, right}
      end
      frames.each_with_index.compact_map { |frame, index| frame if keep[index] }.to_a
    end

    # Only contiguous selected runs participate. Endpoints and all held
    # values are anchors. Simplification leaves eased segments untouched.
    def filter_keys(clip : PropertyClip, refs : Enumerable(KeyRef), mode : String, amount : Float64, seed : Int32 = 0) : PropertyClip
      raise ArgumentError.new("Unknown filter") unless %w[smooth noise simplify].includes?(mode)
      raise ArgumentError.new("Invalid filter amount") unless amount.finite? && amount >= 0
      require_keys(clip, refs)
      random = Random.new(seed.to_u64!)
      selected = refs.group_by(&.path)
      tracks = clip.tracks.map do |track|
        keys = selected[track.path]? || next track
        next track if track.held?
        times = keys.map { |ref| track.keyframes.find! { |key| same_time?(key.time, ref.time) }.time }.to_set
        runs = track.keyframes.chunks { |key| times.includes?(key.time) && (mode != "simplify" || key.easing == "linear" && !key.tangents) }
        output = [] of PropertyKeyframe
        runs.each do |chosen, run|
          if !chosen || run.size < 3
            output.concat(run)
          elsif mode == "simplify"
            output.concat(reduce_linear(run, amount))
          else
            filter_run(output, run, mode, amount, random)
          end
        end
        PropertyTrack.new(track.path, output)
      end
      clip.with(tracks: tracks)
    end

    private def filter_run(output, run, mode, amount, random)
      run.each_with_index do |frame, index|
        if index == 0 || index == run.size - 1
          output << frame
          next
        end
        before, after = run[index - 1], run[index + 1]
        fraction = (frame.time - before.time) / (after.time - before.time)
        values = frame.values.map_with_index do |value, part|
          mean = before.values[part] + fraction * (after.values[part] - before.values[part])
          mode == "noise" ? value + amount * (random.rand * 2 - 1) : value + (mean - value) * amount.clamp(0.0, 1.0)
        end
        output << frame.copy_with(values: values)
      end
    end

    def repeat_keys(clip : PropertyClip, refs : Enumerable(KeyRef)) : PropertyClip
      data = copy_keys(clip, refs)
      return clip if refs.empty?
      start = refs.max_of(&.time) + 1.0 / clip.frame_rate
      finish = start + refs.max_of(&.time) - refs.min_of(&.time)
      paste_keys(clip.with(duration: {clip.duration, finish}.max), data, start).first
    end

    def loop_gaps(clip : PropertyClip, tolerance : Float64 = 1e-5) : Array(String)
      clip.tracks.select do |track|
        if track.held?
          track.held_value(0.0) != track.held_value(clip.duration)
        else
          first = track.sample(0.0)
          track.sample(clip.duration).each_with_index.any? { |value, index| (value - first[index]).abs > tolerance }
        end
      end.map(&.path)
    end

    def close_loop(clip : PropertyClip) : PropertyClip
      loop_gaps(clip).reduce(clip) do |updated, path|
        first = updated.tracks.find!(&.path.==(path)).keyframes.first
        set_keyframe(updated, path, first.copy_with(time: clip.duration))
      end
    end

    # The keys *refs* name as clipboard JSON, with times relative to the
    # earliest one: `{"keys": [{"path", "time", "keyframe"}]}`.
    def copy_keys(clip : PropertyClip, refs : Enumerable(KeyRef)) : JSON::Any
      require_keys(clip, refs)
      found = refs.map do |ref|
        track = clip.track?(ref.path) || raise ArgumentError.new("Unknown track #{ref.path}")
        {track.path, track.keyframe?(ref.time) || raise ArgumentError.new("No keyframe at #{ref.time} on #{ref.path}")}
      end
      start = found.min_of?(&.[1].time) || 0.0
      JSON::Any.new({"keys" => JSON::Any.new(found.map do |(path, frame)|
        JSON::Any.new({"path" => JSON::Any.new(path), "time" => JSON::Any.new(frame.time - start), "keyframe" => frame.to_json_any})
      end)})
    end

    # Pastes clipboard JSON from `#copy_keys` with its earliest key at
    # *time*, onto the same track paths (made when missing). Pasted keys
    # replace keys at the same times. Returns the clip and the pasted keys.
    def paste_keys(clip : PropertyClip, data : JSON::Any, time : Float64) : Tuple(PropertyClip, Array(KeyRef))
      entries = data["keys"]?.try(&.as_a?) || raise ArgumentError.new("Pasted keys need a keys array")
      pasted = [] of KeyRef
      entries.each do |entry|
        path = entry["path"]?.try(&.as_s?) || raise ArgumentError.new("A pasted key needs a path")
        offset = entry["time"]?.try { |raw| raw.as_f? || raw.as_i64?.try(&.to_f64) } || 0.0
        frame = PropertyKeyframe.from_json_any(entry["keyframe"]? || raise ArgumentError.new("A pasted key needs a keyframe"))
        frame = frame.copy_with(time: time + offset)
        clip = set_keyframe(clip, path, frame)
        pasted << KeyRef.new(path, frame.time)
      end
      {clip, pasted}
    end

    private def retime(clip : PropertyClip, refs : Enumerable(KeyRef), & : Float64 -> Float64) : PropertyClip
      require_keys(clip, refs)
      tracks = clip.tracks.map do |track|
        chosen = refs.select(&.path.==(track.path))
        next track if chosen.empty?
        moved, kept = track.keyframes.partition { |frame| chosen.any? { |ref| same_time?(ref.time, frame.time) } }
        moved = moved.map do |frame|
          time = yield frame.time
          raise ArgumentError.new("Key on #{track.path} would move before 0") if time < -PropertyClip::TIME_EPSILON
          frame.copy_with(time: {time, 0.0}.max)
        end
        kept = kept.reject { |frame| moved.any? { |other| same_time?(other.time, frame.time) } }
        PropertyTrack.new(track.path, kept + moved)
      end
      clip.with(tracks: tracks)
    end

    private def edit_keys(clip : PropertyClip, refs : Enumerable(KeyRef), & : PropertyKeyframe, PropertyTrack -> PropertyKeyframe) : PropertyClip
      require_keys(clip, refs)
      tracks = clip.tracks.map do |track|
        next track unless refs.any?(&.path.==(track.path))
        PropertyTrack.new(track.path, track.keyframes.map do |frame|
          if refs.any? { |ref| ref.path == track.path && same_time?(ref.time, frame.time) }
            yield frame, track
          else
            frame
          end
        end)
      end
      clip.with(tracks: tracks)
    end

    # Turns named-ease and `"bezier"` keys among *refs* into `"curve"` keys
    # with the same shape: they and the key after each take `Free` tangents
    # with the slopes their track's channels give them.
    private def bake_legacy(clip : PropertyClip, refs : Enumerable(KeyRef)) : PropertyClip
      require_keys(clip, refs)
      tracks = clip.tracks.map do |track|
        frames = track.keyframes.dup
        baked = Set(Int32).new
        track.keyframes.each_with_index do |frame, index|
          next if frame.curve? || !frame.interpolation.bezier? || index == frames.size - 1
          next unless refs.any? { |ref| ref.path == track.path && same_time?(ref.time, frame.time) }
          frames[index] = frames[index].copy_with(easing: PropertyKeyframe::CURVE, control: nil)
          baked << index << index + 1
        end
        next track if baked.empty?
        baked.each do |index|
          frames[index] = frames[index].copy_with(tangents: Array(KeyTangent).new(track.arity) do |part|
            curve = track.channel(part)
            key = curve.keys[index]
            KeyTangent.new(TangentMode::Free, curve.in_slope(index), curve.out_slope(index), key.in_weight, key.out_weight)
          end)
        end
        PropertyTrack.new(track.path, frames)
      end
      clip.with(tracks: tracks)
    end

    private def replace_track(clip : PropertyClip, path : String, frames : Array(PropertyKeyframe)) : PropertyClip
      track = PropertyTrack.new(path, frames)
      tracks = clip.tracks.dup
      if index = tracks.index(&.path.==(path))
        tracks[index] = track
      else
        tracks << track
      end
      clip.with(tracks: tracks)
    end

    private def require_keys(clip : PropertyClip, refs : Enumerable(KeyRef)) : Nil
      refs.each do |ref|
        track = clip.track?(ref.path) || raise ArgumentError.new("Unknown track #{ref.path}")
        track.keyframe?(ref.time) || raise ArgumentError.new("No keyframe at #{ref.time} on #{ref.path}")
      end
    end

    private def same_time?(left : Float64, right : Float64) : Bool
      (left - right).abs < PropertyClip::TIME_EPSILON
    end
  end
end
