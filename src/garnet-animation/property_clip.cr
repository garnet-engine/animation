require "garnet-expression"
require "./sprite_sequence"
require "json"
require "./ease"
require "./event_track"
require "./curve"

module Garnet::Animation
  # The tangent of one value component of a `PropertyKeyframe`, used by
  # `"curve"` segments: how its slopes are chosen (`TangentMode`), the stored
  # slopes (value change per second) of `Aligned` and `Free` tangents, and
  # how far each handle reaches as a fraction of its segment (see `CurveKey`).
  record KeyTangent,
    mode : TangentMode = TangentMode::Auto,
    in_slope : Float64 = 0.0,
    out_slope : Float64 = 0.0,
    in_weight : Float64 = 1.0 / 3.0,
    out_weight : Float64 = 1.0 / 3.0 do
    DEFAULT_WEIGHT = 1.0 / 3.0

    def to_json_any : JSON::Any
      fields = {"mode" => JSON::Any.new(mode.to_s.underscore)}
      if mode.stored?
        fields["in_slope"] = JSON::Any.new(in_slope)
        fields["out_slope"] = JSON::Any.new(out_slope)
      end
      fields["in_weight"] = JSON::Any.new(in_weight) unless in_weight == DEFAULT_WEIGHT
      fields["out_weight"] = JSON::Any.new(out_weight) unless out_weight == DEFAULT_WEIGHT
      JSON::Any.new(fields)
    end

    def self.from_json_any(node : JSON::Any) : self
      obj = node.as_h? || raise ArgumentError.new("Key tangent must be a JSON object")
      raw_mode = obj["mode"]?.try(&.as_s?) || "auto"
      mode = TangentMode.parse?(raw_mode) || raise ArgumentError.new("Unknown tangent mode #{raw_mode.inspect}")
      number = ->(name : String, default : Float64) do
        if raw = obj[name]?
          raw.as_f? || raw.as_i64?.try(&.to_f64) || raise ArgumentError.new("Tangent #{name} must be a number")
        else
          default
        end
      end
      tangent = new(mode, number.call("in_slope", 0.0), number.call("out_slope", 0.0),
        number.call("in_weight", DEFAULT_WEIGHT), number.call("out_weight", DEFAULT_WEIGHT))
      tangent.check
      tangent
    end

    # Raises `ArgumentError` unless the slopes are finite and the weights within `0..1`.
    def check : Nil
      raise ArgumentError.new("Tangent slopes must be finite") unless in_slope.finite? && out_slope.finite?
      unless 0.0 <= in_weight <= 1.0 && 0.0 <= out_weight <= 1.0
        raise ArgumentError.new("Tangent weights must be within 0..1")
      end
    end
  end

  # One keyframe in a serialized `.anim.json` property or bone track.
  #
  # `easing` says how the track moves from this key to the next:
  #
  # * `"linear"`, `"hold"` (constant), a named `Ease` (`"ease_out"`,
  #   `"out_back"`…) or `"bezier"` with normalized `control` points
  #   `[x1, y1, x2, y2]` (CSS style), the same for every value component;
  # * `"curve"`: a cubic Bezier per value component through this key's out
  #   tangent and the next key's in tangent, as `Curve` evaluates it.
  #   `tangents` holds one `KeyTangent` per value component (`Auto` when
  #   left out). This is the model curve editors key in.
  record PropertyKeyframe,
    time : Float64,
    values : Array(Float64),
    easing : String = "linear",
    control : Array(Float64)? = nil,
    tangents : Array(KeyTangent)? = nil,
    literal : JSON::Any? = nil do
    # A held value uses the same time/key selection machinery as a curve.
    def self.held(time : Float64, value : JSON::Any) : self
      new(time, [0.0], "hold", literal: value)
    end

    # The easing of Bezier segments with per-component tangents.
    CURVE = "curve"

    # The interpolation this key's easing gives its segment in a `Curve`.
    def interpolation : CurveInterpolation
      case easing
      when "hold"   then CurveInterpolation::Constant
      when "linear" then CurveInterpolation::Linear
      else               CurveInterpolation::Bezier
      end
    end

    # The tangent of value component *component* (`Auto` when unset).
    def tangent(component : Int32) : KeyTangent
      tangents.try(&.[component]?) || KeyTangent.new
    end

    # Whether this key's segment uses per-component tangents (`"curve"`).
    def curve? : Bool
      easing == CURVE
    end

    def to_json_any : JSON::Any
      fields = {
        "time"   => JSON::Any.new(time),
        "values" => JSON::Any.new(values.map { |val| JSON::Any.new(val) }),
        "easing" => JSON::Any.new(easing),
      }
      literal.try { |value| fields["literal"] = value }
      control.try { |pts| fields["control"] = JSON::Any.new(pts.map { |val| JSON::Any.new(val) }) }
      tangents.try { |list| fields["tangents"] = JSON::Any.new(list.map(&.to_json_any)) }
      JSON::Any.new(fields)
    end

    def self.from_json_any(node : JSON::Any) : self
      obj = node.as_h? || raise ArgumentError.new("Keyframe must be a JSON object")
      time = parse_number(obj["time"]?, "Keyframe requires numeric time")
      return held(time, obj["literal"]) if obj.has_key?("literal")
      raw_values = obj["values"]?.try(&.as_a?) || raise ArgumentError.new("Keyframe requires values array")
      raise ArgumentError.new("Keyframe values cannot be empty") if raw_values.empty?
      values = raw_values.map { |val| parse_number(val, "Keyframe value must be numeric") }
      easing = obj["easing"]?.try(&.as_s?) || "linear"
      control = obj["control"]?.try(&.as_a?).try do |arr|
        arr.map { |val| parse_number(val, "Control point must be numeric") }
      end
      tangents = obj["tangents"]?.try(&.as_a?).try(&.map { |item| KeyTangent.from_json_any(item) })
      new(time, values, easing, control, tangents)
    end

    private def self.parse_number(val : JSON::Any?, message : String) : Float64
      val.try { |item| item.as_f? || item.as_i64?.try(&.to_f64) } || raise ArgumentError.new(message)
    end
  end

  # A named animation curve targeting any numeric property or bone channel path
  # (e.g. `"hero.transform.position"`, `"bone:spine.rotation"`).
  #
  # Each value component also reads as a scalar `Curve` (`#channel`), the
  # form curve editors draw and edit: `"curve"` segments exactly, and the
  # other easings as the closest Bezier (exact for `"bezier"` controls).
  class PropertyTrack
    getter path : String
    getter keyframes : Array(PropertyKeyframe)
    @channels : Array(Curve)? = nil
    @easings : Array(Easing)

    def initialize(@path : String, keyframes : Enumerable(PropertyKeyframe))
      raise ArgumentError.new("Track path cannot be empty") if @path.strip.empty?
      @keyframes = keyframes.to_a.sort_by(&.time)
      raise ArgumentError.new("Track #{@path} requires at least one keyframe") if @keyframes.empty?
      arity = @keyframes.first.values.size
      @keyframes.each do |frame|
        if invalid_literal?(frame)
          raise ArgumentError.new("Held properties require a literal at every key and hold interpolation")
        end
        raise ArgumentError.new("Track #{@path} keyframe time must be >= 0") if frame.time < 0.0 || !frame.time.finite?
        raise ArgumentError.new("Track #{@path} keyframes must have matching value count") if frame.values.size != arity
        raise ArgumentError.new("Track #{@path} keyframe values must be finite") unless frame.values.all?(&.finite?)
        if (tangents = frame.tangents) && tangents.size != arity
          raise ArgumentError.new("Track #{@path} keyframe needs one tangent per value (#{arity}), got #{tangents.size}")
        end
      end
      @keyframes.each_cons_pair do |left, right|
        raise ArgumentError.new("Track #{@path} keyframe times must be strictly increasing") unless left.time < right.time
      end
      @easings = @keyframes.map { |frame| resolve_easing(frame.easing, frame.control) }
    end

    private def invalid_literal?(frame : PropertyKeyframe) : Bool
      frame.literal.nil? != @keyframes.first.literal.nil? || (!frame.literal.nil? && frame.easing != "hold")
    end

    def held? : Bool
      !@keyframes.first.literal.nil?
    end

    def held_value(time : Float64) : JSON::Any
      index = @keyframes.bsearch_index { |key| key.time > time } || @keyframes.size
      @keyframes[{0, index - 1}.max].literal || raise ArgumentError.new("Not a held track")
    end

    def arity : Int32
      @keyframes.first.values.size
    end

    def end_time : Float64
      @keyframes.last.time
    end

    # The keyframe at *time* (within a microsecond), if any.
    def keyframe?(time : Float64) : PropertyKeyframe?
      @keyframes.find { |frame| (frame.time - time).abs < PropertyClip::TIME_EPSILON }
    end

    # Value component *component* as a scalar curve (see the class docs).
    def channel(component : Int32) : Curve
      channels[component]? || raise IndexError.new("Track #{@path} has no component #{component}")
    end

    # Every value component as a scalar curve, in component order.
    def channels : Array(Curve)
      @channels ||= Array(Curve).new(arity) { |component| build_channel(component) }
    end

    # Samples this track at *time* directly into *dest* without allocating.
    # Returns the number of lanes written (`#arity`).
    def sample_into(time : Float64, dest : Slice(Float64)) : Int32
      count = arity
      raise ArgumentError.new("Destination slice too small (#{dest.size} < #{count})") if dest.size < count
      first = @keyframes.first
      if time <= first.time
        count.times { |i| dest[i] = first.values[i] }
        return count
      end
      last = @keyframes.last
      if time >= last.time
        count.times { |i| dest[i] = last.values[i] }
        return count
      end
      right_idx = @keyframes.bsearch_index { |frame| frame.time > time } || (@keyframes.size - 1)
      left_idx = right_idx - 1
      left = @keyframes[left_idx]
      right = @keyframes[right_idx]
      if left.curve?
        curves = channels
        count.times { |i| dest[i] = curves[i].sample(time) }
        return count
      end
      span = right.time - left.time
      raw_t = span > 0.0 ? (time - left.time) / span : 1.0
      amount = @easings[left_idx].transform(raw_t)
      count.times do |i|
        start = left.values[i]
        dest[i] = start + (right.values[i] - start) * amount
      end
      count
    end

    def sample(time : Float64) : Array(Float64)
      result = Array(Float64).new(arity, 0.0)
      sample_into(time, result.to_unsafe.to_slice(arity))
      result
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

    # Component *component* as curve keys. Keys of `"curve"`, `"hold"` and
    # `"linear"` segments keep their tangents; a segment with another easing
    # becomes a Bezier whose handles match it: exactly for `"bezier"`
    # controls, and from the easing's slopes at its ends otherwise.
    private def build_channel(component : Int32) : Curve
      keys = @keyframes.map do |frame|
        tangent = frame.tangent(component)
        CurveKey.new(frame.time, frame.values[component], frame.interpolation, tangent.mode,
          tangent.in_slope, tangent.out_slope, tangent.in_weight, tangent.out_weight)
      end
      legacy = (0...@keyframes.size - 1).select do |index|
        frame = @keyframes[index]
        !frame.curve? && frame.interpolation.bezier?
      end
      return Curve.new(keys) if legacy.empty?
      base = Curve.new(keys)
      ins = Array(Float64).new(keys.size) { |index| base.in_slope(index) }
      outs = Array(Float64).new(keys.size) { |index| base.out_slope(index) }
      in_weights = keys.map(&.in_weight)
      out_weights = keys.map(&.out_weight)
      freed = Set(Int32).new
      legacy.each do |index|
        span = keys[index + 1].time - keys[index].time
        delta = keys[index + 1].value - keys[index].value
        x1, y1, x2, y2 = easing_handles(@keyframes[index])
        outs[index] = x1 > 0 ? y1 * delta / (x1 * span) : 0.0
        out_weights[index] = x1.clamp(0.0, 1.0)
        ins[index + 1] = x2 < 1 ? (1.0 - y2) * delta / ((1.0 - x2) * span) : 0.0
        in_weights[index + 1] = (1.0 - x2).clamp(0.0, 1.0)
        freed << index << index + 1
      end
      Curve.new(keys.map_with_index do |key, index|
        next key unless freed.includes?(index)
        key.copy_with(tangent_mode: TangentMode::Free, in_slope: ins[index], out_slope: outs[index],
          in_weight: in_weights[index], out_weight: out_weights[index])
      end)
    end

    # Normalized `{x1, y1, x2, y2}` handles for a non-curve Bezier easing.
    private def easing_handles(frame : PropertyKeyframe) : Tuple(Float64, Float64, Float64, Float64)
      if frame.easing == "bezier" && (control = frame.control) && control.size == 4
        return {control[0], control[1], control[2], control[3]}
      end
      easing = resolve_easing(frame.easing, frame.control)
      step = 1e-3
      start = (easing.transform(step) - easing.transform(0.0)) / step
      finish = (easing.transform(1.0) - easing.transform(1.0 - step)) / step
      third = 1.0 / 3.0
      {third, start * third, 1.0 - third, 1.0 - finish * third}
    end
  end

  # One named event marker inside a `PropertyClip` or animation graph state.
  # Events fire when playback crosses them (`PropertyClip#crossed_events`).
  record ClipEvent, time : Float64, name : String, payload : String? = nil,
    data : JSON::Any? = nil, duration : Float64 = 0.0, receiver : String? = nil, phase : String = "point" do
    def validate
      raise ArgumentError.new("Invalid event time") unless time.finite? && time >= 0 && duration.finite? && duration >= 0
      raise ArgumentError.new("Invalid event name") if name.strip.empty? || receiver.try(&.strip.empty?)
    end

    def boundaries : Array(ClipEvent)
      return [self] if duration.zero?
      [copy_with(phase: "begin"), copy_with(time: time + duration, phase: "end")]
    end

    def to_json_any : JSON::Any
      fields = {
        "time" => JSON::Any.new(time),
        "name" => JSON::Any.new(name),
      }
      payload.try { |value| fields["payload"] = JSON::Any.new(value) }
      data.try { |value| fields["data"] = value }
      receiver.try { |value| fields["receiver"] = JSON::Any.new(value) }
      fields["duration"] = JSON::Any.new(duration) unless duration.zero?
      JSON::Any.new(fields)
    end

    def self.from_json_any(node : JSON::Any) : self
      obj = node.as_h? || raise ArgumentError.new("ClipEvent must be a JSON object")
      time = obj["time"]?.try { |val| val.as_f? || val.as_i64?.try(&.to_f64) } ||
             raise ArgumentError.new("ClipEvent requires numeric time")
      name = obj["name"]?.try(&.as_s?) || raise ArgumentError.new("ClipEvent requires name")
      raise ArgumentError.new("ClipEvent time must be >= 0") if time < 0.0
      raise ArgumentError.new("ClipEvent name cannot be empty") if name.strip.empty?
      duration = obj["duration"]?.try { |v| v.as_f? || v.as_i64?.try(&.to_f64) || raise ArgumentError.new("Invalid event duration") } || 0.0
      receiver = obj["receiver"]?.try { |v| v.as_s? || raise ArgumentError.new("Invalid event receiver") }
      new(time, name, obj["payload"]?.try(&.as_s?), obj["data"]?, duration, receiver).tap(&.validate)
    end
  end

  # A named point in a `PropertyClip` ("contact", "apex", "loop_start")
  # that never fires: editors show it on the ruler and snap to it, and code
  # can look its time up by name (`PropertyClip#marker_time`).
  record ClipMarker, time : Float64, name : String do
    def to_json_any : JSON::Any
      JSON::Any.new({"time" => JSON::Any.new(time), "name" => JSON::Any.new(name)})
    end

    def self.from_json_any(node : JSON::Any) : self
      obj = node.as_h? || raise ArgumentError.new("ClipMarker must be a JSON object")
      time = obj["time"]?.try { |val| val.as_f? || val.as_i64?.try(&.to_f64) } ||
             raise ArgumentError.new("ClipMarker requires numeric time")
      name = obj["name"]?.try(&.as_s?) || raise ArgumentError.new("ClipMarker requires name")
      raise ArgumentError.new("ClipMarker time must be >= 0") if time < 0.0
      raise ArgumentError.new("ClipMarker name cannot be empty") if name.strip.empty?
      new(time, name)
    end
  end

  # A one-way dependency between tracks. Resolve the order once at edit/load time.
  record PropertyLink, source : String, target : String, scale : Float64 = 1.0, offset : Float64 = 0.0,
    channel : Int32? = nil, response : Curve? = nil, minimum : Float64? = nil, maximum : Float64? = nil,
    formula : String? = nil, inputs : Hash(String, String) = {} of String => String do
    def compile : Expression::Program?
      code = formula
      raise ArgumentError.new("Named inputs require a formula") if !code && !inputs.empty?
      return unless code
      schema = Expression::Schema.new
      schema.variable("v", "Float")
      inputs.each_key do |name|
        raise ArgumentError.new("Invalid input #{name}") if name == "v" || !name.matches?(/\A[a-zA-Z_][a-zA-Z0-9_]*\z/)
        schema.variable(name, "Float")
      end
      Expression.compile(code, schema, expected: Expression::Type::FLOAT)
    rescue ex : Expression::Error
      raise ArgumentError.new("Formula for #{target}: #{ex.message}")
    end

    def evaluate(values : Hash(String, Array(Float64)), program : Expression::Program?) : Array(Float64)
      input = values[source]
      return apply(input) unless program
      env = Expression::HashEnvironment.new
      inputs.each { |name, path| env[name] = values[path].first }
      mapped = (channel.try { |index| [input[index]] } || input).map do |number|
        env["v"] = number
        value = program.float(env)
        raise ArgumentError.new("Non-finite driver #{target}") unless value.finite?
        value
      end
      copy_with(channel: nil).apply(mapped)
    rescue ex : Expression::Error | DivisionByZeroError | OverflowError
      raise ArgumentError.new("Formula for #{target}: #{ex.message}")
    end

    def apply(input : Array(Float64)) : Array(Float64)
      values = channel.try { |i| [input[i]] } || input
      values.map do |v|
        value = (response.try(&.sample(v)) || v) * scale + offset
        value.clamp(minimum || -Float64::INFINITY, maximum || Float64::INFINITY)
      end
    end

    def to_json_any : JSON::Any
      fields = {"source" => JSON::Any.new(source), "target" => JSON::Any.new(target),
                "scale" => JSON::Any.new(scale), "offset" => JSON::Any.new(offset)}
      formula.try { |code| fields["formula"] = JSON::Any.new(code) }
      fields["inputs"] = JSON::Any.new(inputs.transform_values { |path| JSON::Any.new(path) }) unless inputs.empty?
      channel.try { |i| fields["channel"] = JSON::Any.new(i.to_i64) }
      response.try { |curve| fields["response"] = curve.to_json_any }
      minimum.try { |v| fields["minimum"] = JSON::Any.new(v) }
      maximum.try { |v| fields["maximum"] = JSON::Any.new(v) }
      JSON::Any.new(fields)
    end

    def self.from_json_any(node : JSON::Any) : self
      obj = node.as_h? || raise ArgumentError.new("Expected property link")
      source = obj["source"]?.try(&.as_s?) || raise ArgumentError.new("Link needs a source")
      target = obj["target"]?.try(&.as_s?) || raise ArgumentError.new("Link needs a target")
      new(source, target, number(obj["scale"]?, 1.0), number(obj["offset"]?, 0.0),
        obj["channel"]?.try { |v| v.as_i? || raise ArgumentError.new("Expected channel index") },
        obj["response"]?.try { |v| Curve.from_json_any(v) },
        obj["minimum"]?.try { |v| number(v, 0.0) }, obj["maximum"]?.try { |v| number(v, 0.0) },
        obj["formula"]?.try(&.as_s), obj["inputs"]?.try(&.as_h.transform_values(&.as_s)) || {} of String => String)
    rescue TypeCastError
      raise ArgumentError.new("Invalid formula or input bindings")
    end

    private def self.number(value : JSON::Any?, fallback : Float64) : Float64
      return fallback unless value
      value.as_f? || value.as_i64?.try(&.to_f64) || raise ArgumentError.new("Expected a number")
    end

    def output_size(size : Int32) : Int32
      lo, hi = minimum, maximum
      raise ArgumentError.new("Invalid link bounds") if (lo && !lo.finite?) || (hi && !hi.finite?) || (lo && hi && lo > hi)
      index = channel || return size
      raise ArgumentError.new("Invalid channel for #{source}") unless 0 <= index < size
      1
    end

    def self.ordered(tracks : Array(PropertyTrack), links : Enumerable(self)) : Array(self)
      pending = links.to_a.dup
      resolved = tracks.reject(&.held?).to_h { |track| {track.path, track.arity} }
      writers = tracks.map(&.path).to_set
      pending.each do |link|
        raise ArgumentError.new("Invalid link target or multiplier") if link.target.strip.empty? || !link.scale.finite? || !link.offset.finite?
        raise ArgumentError.new("Already driven: #{link.target}") unless writers.add?(link.target)
      end
      ordered = [] of PropertyLink
      until pending.empty?
        ready, pending = pending.partition { |link| resolved.has_key?(link.source) && link.inputs.each_value.all? { |path| resolved.has_key?(path) } }
        raise ArgumentError.new("Cycle or missing numeric driver: #{pending.first.source}") if ready.empty?
        ready.each do |link|
          link.inputs.each_value { |path| raise ArgumentError.new("Expected scalar input #{path}") unless resolved[path] == 1 }
          resolved[link.target] = link.output_size(resolved[link.source])
        end
        ordered.concat(ready)
      end
      ordered
    end
  end

  # Standalone runtime clip format for `.anim.json`: named property/bone curves,
  # timed event markers that fire, and named markers that don't.
  class PropertyClip
    VERSION = 1
    # Keys, events and markers closer than this (seconds) share a time.
    TIME_EPSILON = 1e-6

    getter name : String
    getter duration : Float64
    getter? looping : Bool
    getter tracks : Array(PropertyTrack)
    getter events : Array(ClipEvent)
    getter markers : Array(ClipMarker)
    getter sprite : SpriteSequence?
    getter links : Array(PropertyLink)
    @formulas : Array(Expression::Program?)
    getter frame_rate : Float64
    getter held_tracks : Array(PropertyTrack)

    def initialize(@name : String, @duration : Float64, *, @looping : Bool = true,
                   tracks : Enumerable(PropertyTrack) = [] of PropertyTrack,
                   events : Enumerable(ClipEvent) = [] of ClipEvent,
                   markers : Enumerable(ClipMarker) = [] of ClipMarker,
                   links : Enumerable(PropertyLink) = [] of PropertyLink, @frame_rate : Float64 = 30.0, @sprite : SpriteSequence? = nil)
      @sprite.try(&.validate)
      raise ArgumentError.new("Frame rate must be within 1..1000") unless 1.0 <= @frame_rate <= 1000.0
      raise ArgumentError.new("Clip name cannot be empty") if @name.strip.empty?
      raise ArgumentError.new("Clip duration must be > 0") unless @duration.finite? && @duration > 0.0
      @tracks = tracks.to_a
      @held_tracks = @tracks.select(&.held?)
      @links = PropertyLink.ordered(@tracks, links)
      @formulas = @links.map(&.compile)
      @events = events.to_a.sort_by(&.time)
      @markers = markers.to_a.sort_by(&.time)
      seen = Set(String).new
      @tracks.each do |track|
        raise ArgumentError.new("Duplicate track path #{track.path}") unless seen.add?(track.path)
      end
      @events.each do |event|
        event.validate
        raise ArgumentError.new("Event #{event.name} time #{event.time} exceeds duration #{@duration}") if event.time + event.duration > @duration + TIME_EPSILON
      end
      names = Set(String).new
      @markers.each do |marker|
        raise ArgumentError.new("Duplicate marker #{marker.name}") unless names.add?(marker.name)
        raise ArgumentError.new("Marker #{marker.name} time #{marker.time} exceeds duration #{@duration}") if marker.time > @duration
      end
    end

    # A copy with the given parts replaced.
    def with(*, name : String = @name, duration : Float64 = @duration, looping : Bool = @looping,
             tracks : Enumerable(PropertyTrack) = @tracks, events : Enumerable(ClipEvent) = @events,
             markers : Enumerable(ClipMarker) = @markers, links : Enumerable(PropertyLink) = @links,
             frame_rate : Float64 = @frame_rate, sprite : SpriteSequence? = @sprite) : PropertyClip
      PropertyClip.new(name, duration, looping: looping, tracks: tracks, events: events, markers: markers, links: links, frame_rate: frame_rate, sprite: sprite)
    end

    def track?(path : String) : PropertyTrack?
      @tracks.find(&.path.==(path))
    end

    # The time of marker *name*, if the clip has it.
    def marker_time(name : String) : Float64?
      @markers.find(&.name.==(name)).try(&.time)
    end

    def sprite_pose(time : Float64, direction : String = "down", *, wrap : Bool = @looping) : SpritePose?
      @sprite.try(&.pose(wrap ? wrap_time(time) : time.clamp(0.0, @duration), direction))
    end

    # Samples every track at *time* seconds (wrapping if `#looping?`).
    def sample(time : Float64, *, wrap : Bool = @looping, overrides : Hash(String, Array(Float64))? = nil, diagnostics : Set(String)? = nil) : Hash(String, Array(Float64))
      t = wrap ? wrap_time(time) : time.clamp(0.0, @duration)
      result = {} of String => Array(Float64)
      @tracks.each { |track| result[track.path] = track.sample(t) unless track.held? }
      overrides.try &.each do |path, values|
        if source = result[path]?
          raise ArgumentError.new("Wrong override size for #{path}") unless source.size == values.size
        end
        result[path] = values
      end
      @links.each_with_index do |link, index|
        next unless result.has_key?(link.source) && link.inputs.each_value.all? { |path| result.has_key?(path) }
        result[link.target] = link.evaluate(result, @formulas[index])
      rescue ex : ArgumentError
        raise ex unless diagnostics
        diagnostics << "#{link.target} · #{ex.message}"
      end
      result
    end

    def held_values(time : Float64, *, wrap : Bool = @looping) : Hash(String, JSON::Any)
      t = wrap ? wrap_time(time) : time.clamp(0.0, @duration)
      @held_tracks.to_h { |track| {track.path, track.held_value(t)} }
    end

    # Events crossed in the unwrapped playhead interval `(from, to]`.
    def crossed_events(from : Float64, to : Float64) : Array(ClipEvent)
      return [] of ClipEvent if @events.empty? || to <= from
      markers = @events.flat_map(&.boundaries).map { |event| Marker.new({event.time, @duration}.min.seconds, event) }
      track = EventTrack(ClipEvent).new(markers)
      mode = @looping ? PlaybackMode::Loop : PlaybackMode::Once
      track.crossed(from.seconds, to.seconds, duration: @duration.seconds, mode: mode).map(&.value)
    end

    def to_json_any : JSON::Any
      fields = {
        "version"  => JSON::Any.new(VERSION.to_i64),
        "name"     => JSON::Any.new(@name),
        "duration" => JSON::Any.new(@duration),
        "loop"     => JSON::Any.new(@looping),
        "tracks"   => JSON::Any.new(@tracks.map(&.to_json_any)),
        "events"   => JSON::Any.new(@events.map(&.to_json_any)),
      }
      @sprite.try { |sheet| fields["sprite"] = JSON.parse(sheet.to_json) }
      fields["links"] = JSON::Any.new(@links.map(&.to_json_any)) unless @links.empty?
      fields["frame_rate"] = JSON::Any.new(@frame_rate) unless @frame_rate == 30.0
      fields["markers"] = JSON::Any.new(@markers.map(&.to_json_any)) unless @markers.empty?
      JSON::Any.new(fields)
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
      markers = (obj["markers"]?.try(&.as_a?) || [] of JSON::Any).map { |item| ClipMarker.from_json_any(item) }
      sprite = obj["sprite"]?.try { |v| SpriteSequence.from_json(v.to_json) }
      links, frame_rate = authoring_options(obj)
      new(name, duration, looping: looping, tracks: tracks, events: events, markers: markers, links: links, frame_rate: frame_rate, sprite: sprite)
    end

    private def self.authoring_options(obj : Hash(String, JSON::Any)) : Tuple(Array(PropertyLink), Float64)
      links = (obj["links"]?.try { |val| val.as_a? || raise ArgumentError.new("Expected links array") } || [] of JSON::Any).map { |item| PropertyLink.from_json_any(item) }
      frame_rate = obj["frame_rate"]?.try { |val| val.as_f? || val.as_i64?.try(&.to_f64) || raise ArgumentError.new("Expected frame rate") } || 30.0
      {links, frame_rate}
    end

    private def wrap_time(time : Float64) : Float64
      return 0.0 if time <= 0.0
      @looping ? (time % @duration) : {time, @duration}.min
    end
  end
end
