require "json"
require "./ease"
require "./event_track"

module Garnet::Animation
  # One keyframe in a serialized `.anim.json` property or bone track.
  record PropertyKeyframe,
    time : Float64,
    values : Array(Float64),
    easing : String = "linear",
    control : Array(Float64)? = nil do
    def to_json_any : JSON::Any
      fields = {
        "time"   => JSON::Any.new(time),
        "values" => JSON::Any.new(values.map { |val| JSON::Any.new(val) }),
        "easing" => JSON::Any.new(easing),
      }
      control.try { |pts| fields["control"] = JSON::Any.new(pts.map { |val| JSON::Any.new(val) }) }
      JSON::Any.new(fields)
    end

    def self.from_json_any(node : JSON::Any) : self
      obj = node.as_h? || raise ArgumentError.new("Keyframe must be a JSON object")
      time = parse_number(obj["time"]?, "Keyframe requires numeric time")
      raw_values = obj["values"]?.try(&.as_a?) || raise ArgumentError.new("Keyframe requires values array")
      raise ArgumentError.new("Keyframe values cannot be empty") if raw_values.empty?
      values = raw_values.map { |val| parse_number(val, "Keyframe value must be numeric") }
      easing = obj["easing"]?.try(&.as_s?) || "linear"
      control = obj["control"]?.try(&.as_a?).try do |arr|
        arr.map { |val| parse_number(val, "Control point must be numeric") }
      end
      new(time, values, easing, control)
    end

    private def self.parse_number(val : JSON::Any?, message : String) : Float64
      val.try { |item| item.as_f? || item.as_i64?.try(&.to_f64) } || raise ArgumentError.new(message)
    end
  end

  # A named animation curve targeting any numeric property or bone channel path
  # (e.g. `"hero.transform.position"`, `"bone:spine.rotation"`).
  class PropertyTrack
    getter path : String
    getter keyframes : Array(PropertyKeyframe)

    def initialize(@path : String, keyframes : Enumerable(PropertyKeyframe))
      raise ArgumentError.new("Track path cannot be empty") if @path.strip.empty?
      @keyframes = keyframes.to_a.sort_by(&.time)
      raise ArgumentError.new("Track #{@path} requires at least one keyframe") if @keyframes.empty?
      arity = @keyframes.first.values.size
      @keyframes.each do |frame|
        raise ArgumentError.new("Track #{@path} keyframe time must be >= 0") if frame.time < 0.0
        raise ArgumentError.new("Track #{@path} keyframes must have matching value count") if frame.values.size != arity
      end
      @keyframes.each_cons_pair do |left, right|
        raise ArgumentError.new("Track #{@path} keyframe times must be strictly increasing") unless left.time < right.time
      end
    end

    def arity : Int32
      @keyframes.first.values.size
    end

    def end_time : Float64
      @keyframes.last.time
    end

    def sample(time : Float64) : Array(Float64)
      return @keyframes.first.values.dup if time <= @keyframes.first.time
      return @keyframes.last.values.dup if time >= @keyframes.last.time
      right_idx = @keyframes.index { |frame| frame.time > time } || (@keyframes.size - 1)
      left = @keyframes[right_idx - 1]
      right = @keyframes[right_idx]
      span = right.time - left.time
      raw_t = span > 0.0 ? (time - left.time) / span : 1.0
      amount = resolve_easing(left.easing, left.control).transform(raw_t)
      left.values.map_with_index { |start, idx| start + (right.values[idx] - start) * amount }
    end

    def to_json_any : JSON::Any
      JSON::Any.new({
        "path"      => JSON::Any.new(@path),
        "keyframes" => JSON::Any.new(@keyframes.map(&.to_json_any)),
      })
    end

    def self.from_json_any(node : JSON::Any) : self
      obj = node.as_h? || raise ArgumentError.new("Track must be a JSON object")
      path = obj["path"]?.try(&.as_s?) || raise ArgumentError.new("Track requires path")
      raw_kfs = obj["keyframes"]?.try(&.as_a?) || raise ArgumentError.new("Track requires keyframes array")
      new(path, raw_kfs.map { |item| PropertyKeyframe.from_json_any(item) })
    end

    EASING_ALIASES = {
      "ease_in"     => Ease::InCubic,
      "ease_out"    => Ease::OutCubic,
      "ease_in_out" => Ease::InOutCubic,
      "quad_in"     => Ease::InQuad,
      "quad_out"    => Ease::OutQuad,
      "quad_in_out" => Ease::InOutQuad,
    }

    private def resolve_easing(name : String, control : Array(Float64)?) : Easing
      return Hold.instance if name == "hold"
      if name == "bezier" && control && control.size == 4
        return CubicBezier.new(control[0], control[1], control[2], control[3])
      end
      if mapped = EASING_ALIASES[name]? || Ease.parse?(name)
        return NamedEasing.for(mapped)
      end
      Linear.instance
    end
  end

  # One named event marker inside a `PropertyClip` or animation graph state.
  record ClipEvent, time : Float64, name : String, payload : String? = nil do
    def to_json_any : JSON::Any
      fields = {
        "time" => JSON::Any.new(time),
        "name" => JSON::Any.new(name),
      }
      payload.try { |data| fields["payload"] = JSON::Any.new(data) }
      JSON::Any.new(fields)
    end

    def self.from_json_any(node : JSON::Any) : self
      obj = node.as_h? || raise ArgumentError.new("ClipEvent must be a JSON object")
      time = obj["time"]?.try { |val| val.as_f? || val.as_i64?.try(&.to_f64) } ||
             raise ArgumentError.new("ClipEvent requires numeric time")
      name = obj["name"]?.try(&.as_s?) || raise ArgumentError.new("ClipEvent requires name")
      raise ArgumentError.new("ClipEvent time must be >= 0") if time < 0.0
      raise ArgumentError.new("ClipEvent name cannot be empty") if name.strip.empty?
      new(time, name, obj["payload"]?.try(&.as_s?))
    end
  end

  # Standalone runtime clip format for `.anim.json`: named property/bone curves
  # plus timed event markers.
  class PropertyClip
    VERSION = 1

    getter name : String
    getter duration : Float64
    getter? looping : Bool
    getter tracks : Array(PropertyTrack)
    getter events : Array(ClipEvent)

    def initialize(@name : String, @duration : Float64, *, @looping : Bool = true,
                   tracks : Enumerable(PropertyTrack) = [] of PropertyTrack,
                   events : Enumerable(ClipEvent) = [] of ClipEvent)
      raise ArgumentError.new("Clip name cannot be empty") if @name.strip.empty?
      raise ArgumentError.new("Clip duration must be > 0") unless @duration.finite? && @duration > 0.0
      @tracks = tracks.to_a
      @events = events.to_a.sort_by(&.time)
      seen = Set(String).new
      @tracks.each do |track|
        raise ArgumentError.new("Duplicate track path #{track.path}") unless seen.add?(track.path)
      end
      @events.each do |event|
        raise ArgumentError.new("Event #{event.name} time #{event.time} exceeds duration #{@duration}") if event.time > @duration
      end
    end

    # Samples every track at *time* seconds (wrapping if `#looping?`).
    def sample(time : Float64) : Hash(String, Array(Float64))
      t = wrap_time(time)
      result = {} of String => Array(Float64)
      @tracks.each { |track| result[track.path] = track.sample(t) }
      result
    end

    # Events crossed in the unwrapped playhead interval `(from, to]`.
    def crossed_events(from : Float64, to : Float64) : Array(ClipEvent)
      return [] of ClipEvent if @events.empty? || to <= from
      markers = @events.map { |event| Marker.new(event.time.seconds, event) }
      track = EventTrack(ClipEvent).new(markers)
      mode = @looping ? PlaybackMode::Loop : PlaybackMode::Once
      track.crossed(from.seconds, to.seconds, duration: @duration.seconds, mode: mode).map(&.value)
    end

    def to_json_any : JSON::Any
      JSON::Any.new({
        "version"  => JSON::Any.new(VERSION.to_i64),
        "name"     => JSON::Any.new(@name),
        "duration" => JSON::Any.new(@duration),
        "loop"     => JSON::Any.new(@looping),
        "tracks"   => JSON::Any.new(@tracks.map(&.to_json_any)),
        "events"   => JSON::Any.new(@events.map(&.to_json_any)),
      })
    end

    def to_json : String
      to_json_any.to_pretty_json + "\n"
    end

    def self.from_json(source : String | JSON::Any) : self
      tree = source.is_a?(String) ? JSON.parse(source) : source
      obj = tree.as_h? || raise ArgumentError.new("Animation clip must be a JSON object")
      ver = obj["version"]?.try(&.as_i?) || raise ArgumentError.new("Animation clip requires version")
      raise ArgumentError.new("Unsupported animation clip version #{ver}") unless ver == VERSION
      name = obj["name"]?.try(&.as_s?) || raise ArgumentError.new("Animation clip requires name")
      duration = obj["duration"]?.try { |val| val.as_f? || val.as_i64?.try(&.to_f64) } ||
                 raise ArgumentError.new("Animation clip requires numeric duration")
      looping = obj["loop"]?.try(&.as_bool?) != false
      tracks = (obj["tracks"]?.try(&.as_a?) || [] of JSON::Any).map { |item| PropertyTrack.from_json_any(item) }
      events = (obj["events"]?.try(&.as_a?) || [] of JSON::Any).map { |item| ClipEvent.from_json_any(item) }
      new(name, duration, looping: looping, tracks: tracks, events: events)
    end

    private def wrap_time(time : Float64) : Float64
      return 0.0 if time <= 0.0
      @looping ? (time % @duration) : {time, @duration}.min
    end
  end
end
