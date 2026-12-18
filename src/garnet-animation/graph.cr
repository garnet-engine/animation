require "json"
require "./property_clip"
require "./blend_mesh"

module Garnet::Animation
  # Typed parameter kinds for `AnimationGraph`.
  enum ParameterKind
    Float
    Bool
    Int
    Trigger

    def wire_name : String
      to_s.downcase
    end

    def self.from_wire(name : String) : self
      case name
      when "float"   then Float
      when "bool"    then Bool
      when "int"     then Int
      when "trigger" then Trigger
      else                raise ArgumentError.new("Unknown parameter kind #{name}")
      end
    end
  end

  # Declaration of one parameter on an `AnimationGraph`.
  record ParameterDef,
    name : String,
    kind : ParameterKind,
    default_float : Float64 = 0.0,
    default_bool : Bool = false,
    default_int : Int32 = 0, half_life : Float64 = 0.0, period : Float64 = 0.0 do
    def validate
      unless half_life.finite? && half_life >= 0 && period.finite? && period >= 0
        raise ArgumentError.new("Invalid smoothing or wrap period")
      end
      raise ArgumentError.new("Only floats support smoothing and wrap") if !kind.float? && (half_life > 0 || period > 0)
    end

    def to_json_any : JSON::Any
      default_val = case kind
                    when .float?   then JSON::Any.new(default_float)
                    when .bool?    then JSON::Any.new(default_bool)
                    when .int?     then JSON::Any.new(default_int.to_i64)
                    when .trigger? then JSON::Any.new(false)
                    else                JSON::Any.new(0.0)
                    end
      fields = {"name" => JSON::Any.new(name), "kind" => JSON::Any.new(kind.wire_name), "default" => default_val}
      fields["half_life"] = JSON::Any.new(half_life) if half_life > 0
      fields["period"] = JSON::Any.new(period) if period > 0
      JSON::Any.new(fields)
    end

    def self.from_json_any(node : JSON::Any) : self
      obj = node.as_h? || raise ArgumentError.new("ParameterDef must be an object")
      name = obj["name"]?.try(&.as_s?) || raise ArgumentError.new("ParameterDef requires name")
      raise ArgumentError.new("Parameter name cannot be empty") if name.strip.empty?
      kind = ParameterKind.from_wire(obj["kind"]?.try(&.as_s?) || raise ArgumentError.new("ParameterDef requires kind"))
      build_from_default(name, kind, obj["default"]?).copy_with(half_life: numeric(obj["half_life"]?), period: numeric(obj["period"]?)).tap(&.validate)
    end

    private def self.numeric(value : JSON::Any?) : Float64
      return 0.0 unless value
      value.as_f? || value.as_i64?.try(&.to_f64) || raise ArgumentError.new("Expected number")
    end

    private def self.build_from_default(name : String, kind : ParameterKind, raw : JSON::Any?) : self
      case kind
      when .float?
        val = raw.try { |item| item.as_f? || item.as_i64?.try(&.to_f64) } || 0.0
        new(name, kind, default_float: val)
      when .bool?
        new(name, kind, default_bool: raw.try(&.as_bool?) || false)
      when .int?
        new(name, kind, default_int: raw.try(&.as_i?) || 0)
      else
        new(name, kind)
      end
    end
  end

  # Live typed parameter storage for a `GraphEvaluator`.
  class ParameterSet
    @periods = {} of String => Float64
    @floats = {} of String => Float64
    @bools = {} of String => Bool
    @ints = {} of String => Int32
    @triggers = Set(String).new

    def snapshot : self
      copy = ParameterSet.new
      @floats.each { |k, v| copy.set_float(k, v) }
      @periods.each { |k, v| copy.set_period(k, v) }
      @ints.each { |k, v| copy.set_int(k, v) }
      @bools.each { |k, v| copy.set_bool(k, v) }
      @triggers.each { |k| copy.fire_trigger(k) }
      copy
    end

    def initialize(definitions : Enumerable(ParameterDef) = [] of ParameterDef)
      definitions.each do |defn|
        set_period(defn.name, defn.period) if defn.period > 0
        case defn.kind
        when .float? then @floats[defn.name] = defn.default_float
        when .bool?  then @bools[defn.name] = defn.default_bool
        when .int?   then @ints[defn.name] = defn.default_int
        end
      end
    end

    protected def set_period(name : String, period : Float64)
      @periods[name] = period
    end

    def period(name : String) : Float64
      @periods.fetch(name, 0.0)
    end

    def self.distance(delta : Float64, period : Float64) : Float64
      period > 0 ? (delta + period / 2) % period - period / 2 : delta
    end

    def set_float(name : String, value : Float64) : Nil
      @floats[name] = value
    end

    def float(name : String) : Float64
      @floats[name]? || 0.0
    end

    def set_bool(name : String, value : Bool) : Nil
      @bools[name] = value
    end

    def bool(name : String) : Bool
      @bools[name]? || false
    end

    def set_int(name : String, value : Int32) : Nil
      @ints[name] = value
    end

    def int(name : String) : Int32
      @ints[name]? || 0
    end

    def fire_trigger(name : String) : Nil
      @triggers << name
    end

    def triggered?(name : String) : Bool
      @triggers.includes?(name)
    end

    def consume_trigger(name : String) : Nil
      @triggers.delete(name)
    end
  end

  enum ConditionOp
    Eq
    Neq
    Gt
    Gte
    Lt
    Lte
    Trigger

    def wire_name : String
      to_s.downcase
    end

    def self.from_wire(name : String) : self
      case name
      when "eq"      then Eq
      when "neq"     then Neq
      when "gt"      then Gt
      when "gte"     then Gte
      when "lt"      then Lt
      when "lte"     then Lte
      when "trigger" then Trigger
      else                raise ArgumentError.new("Unknown condition op #{name}")
      end
    end
  end

  # Transition condition evaluated against a `ParameterSet`.
  record Condition,
    parameter : String,
    op : ConditionOp,
    float_value : Float64? = nil,
    bool_value : Bool? = nil,
    int_value : Int32? = nil do
    def satisfied?(params : ParameterSet) : Bool
      return params.triggered?(parameter) if op.trigger?
      unless (bval = bool_value).nil?
        actual = params.bool(parameter)
        return op.eq? ? (actual == bval) : (actual != bval)
      end
      if ival = int_value
        return compare_numbers(params.int(parameter).to_f64, ival.to_f64)
      end
      compare_numbers(params.float(parameter), float_value || 0.0)
    end

    def to_json_any : JSON::Any
      fields = {
        "parameter" => JSON::Any.new(parameter),
        "op"        => JSON::Any.new(op.wire_name),
      }
      if !op.trigger?
        if !(bval = bool_value).nil?
          fields["value"] = JSON::Any.new(bval)
        elsif ival = int_value
          fields["value"] = JSON::Any.new(ival.to_i64)
        elsif fval = float_value
          fields["value"] = JSON::Any.new(fval)
        end
      end
      JSON::Any.new(fields)
    end

    def self.from_json_any(node : JSON::Any) : self
      obj = node.as_h? || raise ArgumentError.new("Condition must be an object")
      parameter = obj["parameter"]?.try(&.as_s?) || raise ArgumentError.new("Condition requires parameter")
      op = ConditionOp.from_wire(obj["op"]?.try(&.as_s?) || raise ArgumentError.new("Condition requires op"))
      return new(parameter, op) if op.trigger?
      raw = obj["value"]? || raise ArgumentError.new("Condition requires value")
      if (bval = raw.as_bool?) != nil
        new(parameter, op, bool_value: bval)
      elsif ival = raw.as_i?
        new(parameter, op, float_value: ival.to_f64, int_value: ival)
      elsif fval = raw.as_f?
        new(parameter, op, float_value: fval)
      else
        raise ArgumentError.new("Condition value must be bool, int or float")
      end
    end

    private def compare_numbers(lhs : Float64, rhs : Float64) : Bool
      case op
      when .eq?  then (lhs - rhs).abs < 1e-6
      when .neq? then (lhs - rhs).abs >= 1e-6
      when .gt?  then lhs > rhs
      when .gte? then lhs >= rhs
      when .lt?  then lhs < rhs
      when .lte? then lhs <= rhs
      else            false
      end
    end
  end

  # Evaluated weight and playback speed for one clip inside a state or blend space.
  record ClipWeight, clip : String, weight : Float32, speed : Float64 = 1.0

  record BlendSample1D, clip : String, threshold : Float64, speed : Float64 = 1.0 do
    def to_json_any : JSON::Any
      JSON::Any.new({
        "clip"      => JSON::Any.new(clip),
        "threshold" => JSON::Any.new(threshold),
        "speed"     => JSON::Any.new(speed),
      })
    end

    def self.from_json_any(node : JSON::Any) : self
      obj = node.as_h? || raise ArgumentError.new("BlendSample1D must be an object")
      clip = obj["clip"]?.try(&.as_s?) || raise ArgumentError.new("BlendSample1D requires clip")
      threshold = obj["threshold"]?.try { |val| val.as_f? || val.as_i64?.try(&.to_f64) } ||
                  raise ArgumentError.new("BlendSample1D requires threshold")
      speed = obj["speed"]?.try { |val| val.as_f? || val.as_i64?.try(&.to_f64) } || 1.0
      new(clip, threshold, speed)
    end
  end

  # Linear 1D blend space (e.g. idle -> walk -> run driven by `"speed"`).
  class BlendSpace1D
    getter parameter : String
    getter samples : Array(BlendSample1D)

    def initialize(@parameter : String, samples : Enumerable(BlendSample1D))
      raise ArgumentError.new("BlendSpace1D parameter cannot be empty") if @parameter.strip.empty?
      @samples = samples.to_a.sort_by(&.threshold)
      raise ArgumentError.new("BlendSpace1D requires at least one sample") if @samples.empty?
    end

    def evaluate(value : Float64, period : Float64 = 0.0) : Array(ClipWeight)
      if period > 0 && @samples.size > 1
        first, last = @samples.first, @samples.last
        value = first.threshold + (value - first.threshold) % period
        if value > last.threshold
          return interpolate(value, last, first.copy_with(threshold: first.threshold + period))
        end
      end
      return [ClipWeight.new(@samples.first.clip, 1.0_f32, @samples.first.speed)] if @samples.size == 1 || value <= @samples.first.threshold
      return [ClipWeight.new(@samples.last.clip, 1.0_f32, @samples.last.speed)] if value >= @samples.last.threshold

      right_idx = @samples.index { |sample| sample.threshold >= value } || (@samples.size - 1)
      left = @samples[right_idx - 1]
      right = @samples[right_idx]
      interpolate(value, left, right)
    end

    private def interpolate(value, left, right)
      span = right.threshold - left.threshold
      alpha = span > 0.0 ? ((value - left.threshold) / span).clamp(0.0, 1.0) : 1.0
      result = [] of ClipWeight
      result << ClipWeight.new(left.clip, (1.0 - alpha).to_f32, left.speed) if (1.0 - alpha) > 1e-5
      result << ClipWeight.new(right.clip, alpha.to_f32, right.speed) if alpha > 1e-5
      result
    end

    def to_json_any : JSON::Any
      JSON::Any.new({
        "type"      => JSON::Any.new("blend1d"),
        "parameter" => JSON::Any.new(@parameter),
        "samples"   => JSON::Any.new(@samples.map(&.to_json_any)),
      })
    end

    def self.from_json_any(obj : Hash(String, JSON::Any)) : self
      parameter = obj["parameter"]?.try(&.as_s?) || raise ArgumentError.new("BlendSpace1D requires parameter")
      raw = obj["samples"]?.try(&.as_a?) || raise ArgumentError.new("BlendSpace1D requires samples")
      new(parameter, raw.map { |item| BlendSample1D.from_json_any(item) })
    end
  end

  record BlendSample2D, clip : String, x : Float64, y : Float64, speed : Float64 = 1.0 do
    def to_json_any : JSON::Any
      JSON::Any.new({
        "clip"  => JSON::Any.new(clip),
        "x"     => JSON::Any.new(x),
        "y"     => JSON::Any.new(y),
        "speed" => JSON::Any.new(speed),
      })
    end

    def self.from_json_any(node : JSON::Any) : self
      obj = node.as_h? || raise ArgumentError.new("BlendSample2D must be an object")
      clip = obj["clip"]?.try(&.as_s?) || raise ArgumentError.new("BlendSample2D requires clip")
      x = obj["x"]?.try { |val| val.as_f? || val.as_i64?.try(&.to_f64) } || raise ArgumentError.new("BlendSample2D requires x")
      y = obj["y"]?.try { |val| val.as_f? || val.as_i64?.try(&.to_f64) } || raise ArgumentError.new("BlendSample2D requires y")
      speed = obj["speed"]?.try { |val| val.as_f? || val.as_i64?.try(&.to_f64) } || 1.0
      new(clip, x, y, speed)
    end
  end

  # Freeform 2D directional blend space (e.g. strafe X / forward Y) using
  # smooth inverse-distance Shepard weights with exact sample interpolation.
  class BlendSpace2D
    getter parameter_x : String
    getter parameter_y : String
    getter samples : Array(BlendSample2D)
    getter interpolation : String
    getter mesh : BlendMesh?
    getter axes : Hash(String, BlendAxis)
    getter weights : Array(String)

    def initialize(@parameter_x : String, @parameter_y : String, samples : Enumerable(BlendSample2D), *, @interpolation = "cartesian", @axes = {} of String => BlendAxis, @weights = [] of String)
      raise ArgumentError.new("BlendSpace2D parameters cannot be empty") if @parameter_x.strip.empty? || @parameter_y.strip.empty?
      @samples = samples.to_a
      raise ArgumentError.new("BlendSpace2D requires at least one sample") if @samples.empty?
      raise ArgumentError.new("Unknown interpolation") unless %w[cartesian directional triangulated direct].includes?(@interpolation)
      raise ArgumentError.new("Invalid blend position") unless @samples.all? { |sample| sample.x.finite? && sample.y.finite? }
      raise ArgumentError.new("Direct mode requires one input per clip") if @interpolation == "direct" && (@weights.size != @samples.size || @weights.any?(&.empty?))
      @axes.each_value(&.validate)
      @mesh = BlendMesh.new(@samples) if @interpolation == "triangulated"
    end

    def evaluate(params : ParameterSet) : Array(ClipWeight)
      if @interpolation == "direct"
        return normalized(@weights.map { |key| params.float(key).clamp(0.0, 1.0) })
      end
      evaluate(params.float(parameter_x), params.float(parameter_y), params.period(parameter_x), params.period(parameter_y))
    end

    private def normalized(raw : Array(Float64)) : Array(ClipWeight)
      total = raw.sum
      return [] of ClipWeight unless total > 0
      @samples.map_with_index { |sample, i| ClipWeight.new(sample.clip, (raw[i]/total).to_f32, sample.speed) }.reject(&.weight.zero?)
    end

    private def directional(x, y)
      radius = ::Math.hypot(x, y)
      angle = ::Math.atan2(y, x)
      raw = @samples.map do |sample|
        length = ::Math.hypot(sample.x, sample.y)
        delta = angle - ::Math.atan2(sample.y, sample.x)
        angular = ::Math.atan2(::Math.sin(delta), ::Math.cos(delta))
        1.0 / ((radius - length)**2 + radius * length * angular**2)
      end
      normalized(raw)
    end

    def evaluate(x : Float64, y : Float64, period_x : Float64 = 0.0, period_y : Float64 = 0.0) : Array(ClipWeight)
      return [ClipWeight.new(@samples.first.clip, 1.0_f32, @samples.first.speed)] if @samples.size == 1
      @samples.each do |sample|
        dx = ParameterSet.distance(x - sample.x, period_x)
        dy = ParameterSet.distance(y - sample.y, period_y)
        return [ClipWeight.new(sample.clip, 1.0_f32, sample.speed)] if dx * dx + dy * dy < 1e-8
      end
      if mesh = @mesh
        return mesh.weights({x, y}).compact_map do |index, amount|
          sample = @samples[index]
          ClipWeight.new(sample.clip, amount.to_f32, sample.speed) if amount > 0
        end
      end
      return directional(x, y) if @interpolation == "directional"
      raw_weights = @samples.map do |sample|
        dx = ParameterSet.distance(x - sample.x, period_x)
        dy = ParameterSet.distance(y - sample.y, period_y)
        1.0 / (dx * dx + dy * dy)
      end
      normalized(raw_weights)
    end

    def to_json_any : JSON::Any
      fields = {
        "type"        => JSON::Any.new("blend2d"),
        "parameter_x" => JSON::Any.new(@parameter_x),
        "parameter_y" => JSON::Any.new(@parameter_y),
        "samples"     => JSON::Any.new(@samples.map(&.to_json_any)),
      }
      fields["interpolation"] = JSON::Any.new(@interpolation) unless @interpolation == "cartesian"
      fields["axes"] = JSON.parse(@axes.to_json) unless @axes.empty?
      fields["weights"] = JSON.parse(@weights.to_json) unless @weights.empty?
      JSON::Any.new(fields)
    end

    def self.from_json_any(obj : Hash(String, JSON::Any)) : self
      px = obj["parameter_x"]?.try(&.as_s?) || raise ArgumentError.new("BlendSpace2D requires parameter_x")
      py = obj["parameter_y"]?.try(&.as_s?) || raise ArgumentError.new("BlendSpace2D requires parameter_y")
      raw = obj["samples"]?.try(&.as_a?) || raise ArgumentError.new("BlendSpace2D requires samples")
      new(px, py, raw.map { |item| BlendSample2D.from_json_any(item) },
        interpolation: obj["interpolation"]?.try(&.as_s) || "cartesian",
        axes: obj["axes"]?.try(&.as_h.transform_values { |v| BlendAxis.from_json(v.to_json) }) || {} of String => BlendAxis,
        weights: obj["weights"]?.try(&.as_a.map(&.as_s)) || [] of String)
    end
  end

  # The motion source of one state: a single clip, a 1D blend space, or a 2D blend space.
  class StateMotion
    getter clip : String?
    getter speed : Float64
    getter? looping : Bool
    getter blend1d : BlendSpace1D?
    getter blend2d : BlendSpace2D?
    getter blend_mode : String

    def initialize(@clip : String? = nil, *, @speed : Float64 = 1.0, @looping : Bool = true,
                   @blend1d : BlendSpace1D? = nil, @blend2d : BlendSpace2D? = nil, @blend_mode : String = "continuous")
      raise ArgumentError.new("Unknown blend mode #{@blend_mode}") unless %w[continuous discrete synchronized].includes?(@blend_mode)
      sources = {@clip ? 1 : 0, @blend1d ? 1 : 0, @blend2d ? 1 : 0}.sum
      raise ArgumentError.new("StateMotion must specify exactly one of clip, blend1d, or blend2d") unless sources == 1
    end

    def self.clip(name : String, *, speed : Float64 = 1.0, looping : Bool = true) : self
      new(name, speed: speed, looping: looping)
    end

    def self.blend_1d(space : BlendSpace1D, *, looping : Bool = true) : self
      new(blend1d: space, looping: looping)
    end

    def self.blend_2d(space : BlendSpace2D, *, looping : Bool = true) : self
      new(blend2d: space, looping: looping)
    end

    def evaluate(params : ParameterSet) : Array(ClipWeight)
      weights = continuous_weights(params)
      return weights if @blend_mode == "continuous" || weights.empty?
      [weights.max_by(&.weight).copy_with(weight: 1_f32)]
    end

    # Synchronized sheets share the first sample's cycle, irrespective of frame count.
    def reference_clip : String?
      return unless @blend_mode == "synchronized"
      @blend1d.try(&.samples.first.clip) || @blend2d.try(&.samples.first.clip)
    end

    private def continuous_weights(params : ParameterSet) : Array(ClipWeight)
      if name = @clip
        [ClipWeight.new(name, 1.0_f32, @speed)]
      elsif space1d = @blend1d
        space1d.evaluate(params.float(space1d.parameter), params.period(space1d.parameter))
      elsif space2d = @blend2d
        space2d.evaluate(params)
      else
        [] of ClipWeight
      end
    end

    def to_json_any : JSON::Any
      if name = @clip
        JSON::Any.new({
          "type"  => JSON::Any.new("clip"),
          "clip"  => JSON::Any.new(name),
          "speed" => JSON::Any.new(@speed),
          "loop"  => JSON::Any.new(@looping),
        })
      elsif space1d = @blend1d
        fields = space1d.to_json_any.as_h.dup
        fields["loop"] = JSON::Any.new(@looping)
        fields["blend_mode"] = JSON::Any.new(@blend_mode) unless @blend_mode == "continuous"
        JSON::Any.new(fields)
      elsif space2d = @blend2d
        fields = space2d.to_json_any.as_h.dup
        fields["loop"] = JSON::Any.new(@looping)
        fields["blend_mode"] = JSON::Any.new(@blend_mode) unless @blend_mode == "continuous"
        JSON::Any.new(fields)
      else
        raise ArgumentError.new("StateMotion has no source")
      end
    end

    def self.from_json_any(node : JSON::Any) : self
      obj = node.as_h? || raise ArgumentError.new("StateMotion must be an object")
      looping = obj["loop"]?.try(&.as_bool?) != false
      mode = obj["blend_mode"]?.try(&.as_s?) || "continuous"
      case obj["type"]?.try(&.as_s?) || "clip"
      when "clip"
        clip = obj["clip"]?.try(&.as_s?) || raise ArgumentError.new("Clip motion requires clip")
        speed = obj["speed"]?.try { |val| val.as_f? || val.as_i64?.try(&.to_f64) } || 1.0
        self.clip(clip, speed: speed, looping: looping)
      when "blend1d"
        new(blend1d: BlendSpace1D.from_json_any(obj), looping: looping, blend_mode: mode)
      when "blend2d"
        new(blend2d: BlendSpace2D.from_json_any(obj), looping: looping, blend_mode: mode)
      else
        raise ArgumentError.new("Unknown state motion type #{obj["type"]?}")
      end
    end
  end

  # One state inside an animation graph layer. `position` is where graph
  # editors draw it (canvas units); the runtime ignores it.
  record StateNode, name : String, motion : StateMotion, events : Array(ClipEvent) = [] of ClipEvent,
    position : Tuple(Float64, Float64)? = nil, on_enter : String? = nil, on_exit : String? = nil, machine : String? = nil, history : Bool = false, comment : String? = nil do
    def to_json_any : JSON::Any
      fields = {
        "name"   => JSON::Any.new(name),
        "motion" => motion.to_json_any,
        "events" => JSON::Any.new(events.map(&.to_json_any)),
      }
      machine.try { |name| fields["machine"] = JSON::Any.new(name) }
      fields["history"] = JSON::Any.new(true) if history
      comment.try { |text| fields["comment"] = JSON::Any.new(text) }
      on_enter.try { |name| fields["on_enter"] = JSON::Any.new(name) }
      on_exit.try { |name| fields["on_exit"] = JSON::Any.new(name) }
      position.try { |(x, y)| fields["position"] = JSON::Any.new([JSON::Any.new(x), JSON::Any.new(y)]) }
      JSON::Any.new(fields)
    end

    def self.from_json_any(node : JSON::Any) : self
      obj = node.as_h? || raise ArgumentError.new("StateNode must be an object")
      name = obj["name"]?.try(&.as_s?) || raise ArgumentError.new("StateNode requires name")
      raise ArgumentError.new("State name cannot be empty") if name.strip.empty?
      motion = StateMotion.from_json_any(obj["motion"]? || raise ArgumentError.new("StateNode requires motion"))
      events = (obj["events"]?.try(&.as_a?) || [] of JSON::Any).map { |item| ClipEvent.from_json_any(item) }
      position = obj["position"]?.try(&.as_a?).try do |pair|
        coords = pair.map { |val| val.as_f? || val.as_i64?.try(&.to_f64) || raise ArgumentError.new("State position must be numeric") }
        raise ArgumentError.new("State position needs two numbers") unless coords.size == 2 && coords.all?(&.finite?)
        {coords[0], coords[1]}
      end
      new(name, motion, events, position, obj["on_enter"]?.try(&.as_s?), obj["on_exit"]?.try(&.as_s?), obj["machine"]?.try(&.as_s?), obj["history"]?.try(&.as_bool) || false, obj["comment"]?.try(&.as_s))
    end
  end

  # One directed state transition (when `from` is `nil`, applies from any state).
  record Transition,
    from : String?,
    to : String,
    duration : Float64 = 0.2,
    conditions : Array(Condition) = [] of Condition,
    has_exit_time : Bool = false,
    exit_time : Float64 = 0.9,
    offset : Float64 = 0.0, easing : String = "linear", interruptible : Bool = true, sync_phase : Bool = false, sync_marker : String? = nil, priority : Int32 = 0, switch_at : Float64 = 0.5 do
    def validate
      raise ArgumentError.new("Invalid transition timing") unless duration.finite? && duration >= 0 && exit_time.finite? && exit_time >= 0 && 0 <= offset <= 1
      raise ArgumentError.new("Invalid discrete switch point") unless 0.0 <= switch_at <= 1.0
      raise ArgumentError.new("Empty synchronization marker") if sync_marker.try(&.strip.empty?)
      ease
    end

    private def ease : Ease
      PropertyTrack::EASING_ALIASES[easing]? || Ease.parse?(easing) || raise ArgumentError.new("Invalid transition easing #{easing}")
    end

    def amount(progress : Float64) : Float32
      NamedEasing.for(ease).transform(progress.clamp(0.0, 1.0)).clamp(0.0, 1.0).to_f32
    end

    def to_json_any : JSON::Any
      fields = {
        "to"            => JSON::Any.new(to),
        "duration"      => JSON::Any.new(duration),
        "conditions"    => JSON::Any.new(conditions.map(&.to_json_any)),
        "has_exit_time" => JSON::Any.new(has_exit_time),
        "exit_time"     => JSON::Any.new(exit_time),
      }
      fields["offset"] = JSON::Any.new(offset) unless offset.zero?
      fields["easing"] = JSON::Any.new(easing) unless easing == "linear"
      fields["priority"] = JSON::Any.new(priority.to_i64) unless priority.zero?
      fields["switch_at"] = JSON::Any.new(switch_at) unless switch_at == 0.5
      fields["interruptible"] = JSON::Any.new(false) unless interruptible
      sync_marker.try { |name| fields["sync_marker"] = JSON::Any.new(name) }
      fields["sync_phase"] = JSON::Any.new(true) if sync_phase
      from.try { |src| fields["from"] = JSON::Any.new(src) }
      JSON::Any.new(fields)
    end

    def self.from_json_any(node : JSON::Any) : self
      obj = node.as_h? || raise ArgumentError.new("Transition must be an object")
      from = obj["from"]?.try(&.as_s?)
      to = obj["to"]?.try(&.as_s?) || raise ArgumentError.new("Transition requires target state `to`")
      duration = obj["duration"]?.try { |val| val.as_f? || val.as_i64?.try(&.to_f64) } || 0.2
      raise ArgumentError.new("Transition duration must be >= 0") if duration < 0.0
      conditions = (obj["conditions"]?.try(&.as_a?) || [] of JSON::Any).map { |item| Condition.from_json_any(item) }
      has_exit = obj["has_exit_time"]?.try(&.as_bool?) || false
      exit_time = obj["exit_time"]?.try { |val| val.as_f? || val.as_i64?.try(&.to_f64) } || 0.9
      with_options(obj, from, to, duration, conditions, has_exit, exit_time)
    end

    private def self.with_options(obj, from, to, duration, conditions, has_exit, exit_time)
      offset = obj["offset"]?.try { |v| v.as_f? || v.as_i64?.try(&.to_f64) || raise ArgumentError.new("Expected numeric offset") } || 0.0
      new(from, to, duration, conditions, has_exit, exit_time, offset,
        obj["easing"]?.try(&.as_s) || "linear", obj["interruptible"]?.try(&.as_bool) != false,
        obj["sync_phase"]?.try(&.as_bool) || false, obj["sync_marker"]?.try(&.as_s),
        obj["priority"]?.try(&.as_i) || 0, obj["switch_at"]?.try { |v| v.as_f? || v.as_i.to_f64 } || 0.5).tap(&.validate)
    rescue TypeCastError
      raise ArgumentError.new("Invalid transition options")
    end
  end

  # Per-bone blend weights (0..1) applied when compositing an animation layer.
  record BoneMask, name : String, weights : Hash(String, Float32) do
    def to_json_any : JSON::Any
      raw = {} of String => JSON::Any
      weights.each { |bone, weight| raw[bone] = JSON::Any.new(weight.to_f64) }
      JSON::Any.new({
        "name"    => JSON::Any.new(name),
        "weights" => JSON::Any.new(raw),
      })
    end

    def self.from_json_any(node : JSON::Any) : self
      obj = node.as_h? || raise ArgumentError.new("BoneMask must be an object")
      name = obj["name"]?.try(&.as_s?) || "mask"
      raw = obj["weights"]?.try(&.as_h?) || raise ArgumentError.new("BoneMask requires weights object")
      weights = {} of String => Float32
      raw.each do |bone, value|
        weight = (value.as_f? || value.as_i64?.try(&.to_f64) || raise ArgumentError.new("Mask weight must be numeric")).to_f32
        raise ArgumentError.new("Mask weight for #{bone} must be in 0..1") unless 0_f32 <= weight <= 1_f32
        weights[bone] = weight
      end
      new(name, weights)
    end
  end

  # One state-machine layer inside an `AnimationGraph` (e.g. Base Locomotion, Upper Body).
  class GraphLayer
    getter name : String
    getter initial_state : String
    getter states : Array(StateNode)
    @by_name : Hash(String, StateNode)
    getter transitions : Array(Transition)
    getter route_order : Array(Int32)
    getter weight : Float32
    getter? additive : Bool
    getter mask : BoneMask?

    def initialize(@name : String, @initial_state : String,
                   states : Enumerable(StateNode),
                   transitions : Enumerable(Transition) = [] of Transition,
                   *, @weight : Float32 = 1.0_f32, @additive : Bool = false, @mask : BoneMask? = nil)
      raise ArgumentError.new("Layer name cannot be empty") if @name.strip.empty?
      raise ArgumentError.new("Layer weight must be in 0..1") unless 0_f32 <= @weight <= 1_f32
      @states = states.to_a
      @by_name = @states.to_h { |state| {state.name, state} }
      @transitions = transitions.to_a
      @route_order = @transitions.each_index.to_a.sort_by { |i| {-@transitions[i].priority.to_i64, i} }
      names = Set(String).new
      @states.each do |state|
        state.events.each(&.validate)
        raise ArgumentError.new("Duplicate state #{state.name} in layer #{@name}") unless names.add?(state.name)
      end
      unless names.includes?(@initial_state)
        raise ArgumentError.new("Initial state #{@initial_state} is not defined in layer #{@name}")
      end
      @transitions.each do |transition|
        transition.validate
        if src = transition.from
          raise ArgumentError.new("Transition from unknown state #{src}") unless names.includes?(src)
        end
        raise ArgumentError.new("Transition to unknown state #{transition.to}") unless names.includes?(transition.to)
      end
    end

    def unreachable : Array(String)
      reached = Set{@initial_state}
      loop do
        previous = reached.size
        @transitions.each do |edge|
          reached << edge.to if edge.from.nil? || reached.includes?(edge.from)
        end
        break if previous == reached.size
      end
      @states.map(&.name).reject { |name| reached.includes?(name) }
    end

    def state(name : String) : StateNode
      @by_name[name]? || raise ArgumentError.new("Unknown state #{name} in layer #{@name}")
    end

    def to_json_any : JSON::Any
      fields = {
        "name"          => JSON::Any.new(@name),
        "initial_state" => JSON::Any.new(@initial_state),
        "weight"        => JSON::Any.new(@weight.to_f64),
        "additive"      => JSON::Any.new(@additive),
        "states"        => JSON::Any.new(@states.map(&.to_json_any)),
        "transitions"   => JSON::Any.new(@transitions.map(&.to_json_any)),
      }
      @mask.try { |bone_mask| fields["mask"] = bone_mask.to_json_any }
      JSON::Any.new(fields)
    end

    def self.from_json_any(node : JSON::Any) : self
      obj = node.as_h? || raise ArgumentError.new("GraphLayer must be an object")
      name = obj["name"]?.try(&.as_s?) || raise ArgumentError.new("GraphLayer requires name")
      initial = obj["initial_state"]?.try(&.as_s?) || raise ArgumentError.new("GraphLayer requires initial_state")
      weight = (obj["weight"]?.try { |val| val.as_f? || val.as_i64?.try(&.to_f64) } || 1.0).to_f32
      additive = obj["additive"]?.try(&.as_bool?) || false
      mask = obj["mask"]?.try { |item| item.raw.nil? ? nil : BoneMask.from_json_any(item) }
      states = (obj["states"]?.try(&.as_a?) || [] of JSON::Any).map { |item| StateNode.from_json_any(item) }
      transitions = (obj["transitions"]?.try(&.as_a?) || [] of JSON::Any).map { |item| Transition.from_json_any(item) }
      new(name, initial, states, transitions, weight: weight, additive: additive, mask: mask)
    end
  end

  # Serializable multi-layer animation state machine & blend-space graph (`.animgraph.json`).
  class AnimationGraph
    VERSION = 1

    getter parameters : Array(ParameterDef)
    getter layers : Array(GraphLayer)
    getter machines : Hash(String, GraphLayer)
    getter sets : Hash(String, Hash(String, String))

    def initialize(parameters : Enumerable(ParameterDef) = [] of ParameterDef,
                   layers : Enumerable(GraphLayer) = [] of GraphLayer, *,
                   machines : Enumerable(GraphLayer) = [] of GraphLayer,
                   @sets : Hash(String, Hash(String, String)) = {} of String => Hash(String, String))
      @machines = {} of String => GraphLayer
      machines.each do |machine|
        raise ArgumentError.new("Duplicate machine #{machine.name}") if @machines.has_key?(machine.name)
        @machines[machine.name] = machine
      end
      @sets.each do |name, slots|
        raise ArgumentError.new("Invalid animation set") if name.strip.empty? || slots.any? { |slot, clip| slot.strip.empty? || clip.strip.empty? }
      end
      @parameters = parameters.to_a
      @layers = layers.to_a
      param_names = Set(String).new
      @parameters.each do |param|
        param.validate
        raise ArgumentError.new("Duplicate parameter #{param.name}") unless param_names.add?(param.name)
      end
      layer_names = Set(String).new
      @layers.each do |layer|
        raise ArgumentError.new("Duplicate layer #{layer.name}") if @machines.has_key?(layer.name) || !layer_names.add?(layer.name)
      end
      validate_machines
    end

    # Canvas regions share a namespace. Only root layers contribute to the mixer.
    def region?(name : String) : GraphLayer?
      @machines[name]? || @layers.find(&.name.==(name))
    end

    def to_json_any : JSON::Any
      fields = {
        "version"    => JSON::Any.new(VERSION.to_i64),
        "parameters" => JSON::Any.new(@parameters.map(&.to_json_any)),
        "layers"     => JSON::Any.new(@layers.map(&.to_json_any)),
      }
      fields["machines"] = JSON::Any.new(@machines.values.map(&.to_json_any)) unless @machines.empty?
      fields["sets"] = JSON.parse(@sets.to_json) unless @sets.empty?
      JSON::Any.new(fields)
    end

    def to_json : String
      to_json_any.to_pretty_json + "\n"
    end

    def self.from_json(source : String | JSON::Any) : self
      tree = source.is_a?(String) ? JSON.parse(source) : source
      obj = tree.as_h? || raise ArgumentError.new("AnimationGraph must be a JSON object")
      ver = obj["version"]?.try(&.as_i?) || raise ArgumentError.new("AnimationGraph requires version")
      raise ArgumentError.new("Unsupported AnimationGraph version #{ver}") unless ver == VERSION
      params = (obj["parameters"]?.try(&.as_a?) || [] of JSON::Any).map { |item| ParameterDef.from_json_any(item) }
      layers = (obj["layers"]?.try(&.as_a?) || [] of JSON::Any).map { |item| GraphLayer.from_json_any(item) }
      machines = obj["machines"]?.try(&.as_a.map { |entry| GraphLayer.from_json_any(entry) }) || [] of GraphLayer
      sets = obj["sets"]?.try(&.as_h.transform_values(&.as_h.transform_values(&.as_s))) || {} of String => Hash(String, String)
      new(params, layers, machines: machines, sets: sets)
    rescue TypeCastError
      raise ArgumentError.new("Invalid controller structure")
    end
  end

  record FiredEvent, layer : String, state : String, name : String, payload : String?, time : Float64,
    data : JSON::Any? = nil, receiver : String? = nil, phase : String = "point" do
    def self.from_event(layer : String, state : String, event : ClipEvent)
      new(layer, state, event.name, event.payload, event.time, event.data, event.receiver, event.phase)
    end
  end
  record ClipSample, clip : String, time : Float64, weight : Float32, looping : Bool

  record LayerEvaluation,
    layer : String,
    state : String,
    weight : Float32,
    additive : Bool,
    mask : BoneMask?,
    from_samples : Array(ClipSample)?,
    to_samples : Array(ClipSample),
    blend_alpha : Float32,
    switch_at : Float32 = 0.5_f32

  record Decision, layer : String, index : Int32, from : String, to : String, reason : String do
    def taken? : Bool
      reason == "taken"
    end
  end

  record LayerClock, elapsed : Float64, normalized : Float64, outgoing : String?, progress : Float64?

  record TraceFrame, time : Float64, decisions : Array(Decision), poses : Array(LayerEvaluation),
    parameters : ParameterSet, events : Array(FiredEvent), clocks : Hash(String, LayerClock), advance_ns : Int64

  # Deterministic runtime evaluator for an `AnimationGraph`.
  class GraphEvaluator
    private class LayerRuntime
      property? entered = false
      getter resume = {} of String => String
      property current : String
      property elapsed : Float64 = 0.0
      property outgoing : String? = nil
      property outgoing_elapsed : Float64 = 0.0
      property fade_rule : Transition?
      property fade_elapsed : Float64 = 0.0
      property fade_duration : Float64 = 0.0

      def initialize(@current : String)
      end
    end

    getter history = [] of TraceFrame
    @smooth = {} of String => ParameterDef
    @targets = {} of String => Float64
    @capacity = 0
    @clock = 0.0
    @decisions = [] of Decision

    def record(capacity : Int32) : Nil
      raise ArgumentError.new("Invalid trace capacity") if capacity < 0
      @capacity = capacity
      @history.clear
    end

    getter graph : AnimationGraph
    getter parameters : ParameterSet
    @clip_durations : Hash(String, Float64)
    @runtimes : Hash(String, LayerRuntime)

    def initialize(@graph : AnimationGraph, clip_durations : Hash(String, Float64) = {} of String => Float64,
                   *, animation_set : String? = nil, overrides : Hash(String, String) = {} of String => String, @clips : Hash(String, PropertyClip) = {} of String => PropertyClip)
      @overrides = animation_set ? (@graph.sets[animation_set]? || raise ArgumentError.new("Unknown animation set #{animation_set}")).merge(overrides) : overrides.dup
      @parameters = ParameterSet.new(@graph.parameters)
      @graph.parameters.each { |param| @smooth[param.name] = param if param.half_life > 0 }
      @clip_durations = clip_durations.dup
      @clips.each { |name, clip| @clip_durations[name] = clip.duration }
      @runtimes = {} of String => LayerRuntime
      @graph.layers.each { |layer| @runtimes[layer.name] = LayerRuntime.new(@graph.entry(layer, layer.initial_state)) }
    end

    def set_float(name : String, value : Float64) : Nil
      if @smooth.has_key?(name)
        @targets[name] = value
      else
        @parameters.set_float(name, value)
      end
    end

    private def smooth_inputs(dt : Float64)
      @targets.each do |name, target|
        param = @smooth[name]
        current = @parameters.float(name)
        delta = ParameterSet.distance(target - current, param.period)
        value = current + delta * (1.0 - 0.5 ** (dt / param.half_life))
        @parameters.set_float(name, param.period > 0 ? value % param.period : value)
      end
    end

    def set_bool(name : String, value : Bool) : Nil
      @parameters.set_bool(name, value)
    end

    def set_int(name : String, value : Int32) : Nil
      @parameters.set_int(name, value)
    end

    def fire_trigger(name : String) : Nil
      @parameters.fire_trigger(name)
    end

    def current_state(layer_name : String) : String
      @runtimes[layer_name].current
    end

    def state_time(layer_name : String) : Float64
      @runtimes[layer_name].elapsed
    end

    def transitioning?(layer_name : String) : Bool
      !@runtimes[layer_name].outgoing.nil?
    end

    # The state a transition on *layer_name* is fading out of, while one runs.
    def outgoing_state(layer_name : String) : String?
      @runtimes[layer_name].outgoing
    end

    # How far the running transition on *layer_name* is (`0..1`), or nil
    # when none runs.
    def transition_progress(layer_name : String) : Float64?
      runtime = @runtimes[layer_name]
      return unless runtime.outgoing
      runtime.fade_duration > 0.0 ? (runtime.fade_elapsed / runtime.fade_duration).clamp(0.0, 1.0) : 1.0
    end

    # Advances every layer by *delta*, evaluates transitions and collects all
    # crossed state events in deterministic order.
    def advance(delta : Time::Span) : Array(FiredEvent)
      raise ArgumentError.new("Animation delta cannot be negative") if delta < Time::Span.zero
      started = Time.instant if @capacity > 0
      dt = delta.total_seconds
      smooth_inputs(dt) unless @targets.empty?
      @clock += dt
      snapshot = @parameters.snapshot if @capacity > 0
      fired = [] of FiredEvent
      @graph.layers.each do |layer|
        advance_layer(layer, @runtimes[layer.name], dt, fired)
      end
      if snapshot && started
        elapsed = (Time.instant - started).total_nanoseconds.to_i64
        clocks = @graph.layers.to_h do |layer|
          name = layer.name
          {name, LayerClock.new(state_time(name), normalized_time(name), outgoing_state(name), transition_progress(name))}
        end
        @history.shift if @history.size >= @capacity
        @history << TraceFrame.new(@clock, @decisions, evaluate, snapshot, fired.dup, clocks, elapsed)
        @decisions = [] of Decision
      end
      fired
    end

    private def marker_phase(state : StateNode, name : String) : Float64?
      id = state.motion.clip || state.motion.reference_clip || return
      clip = @clips[resolve_clip(id)]? || return
      return unless clip.duration > 0
      clip.marker_time(name).try { |time| time / clip.duration }
    end

    private def destination_start(rule : Transition, phase : Float64, source : StateNode, dest : StateNode) : Float64
      if marker = rule.sync_marker
        from = marker_phase(source, marker)
        to = marker_phase(dest, marker)
        phase += to - from if to && from
      end
      fraction = rule.sync_phase || rule.sync_marker ? (phase + rule.offset) % 1.0 : rule.offset
      fraction * state_duration(dest)
    end

    # Evaluate a transition in isolation without consuming triggers or changing runtime state.
    def audition(layer_name : String, transition : Transition, progress : Float64, *, source_phase : Float64? = nil) : LayerEvaluation
      layer = @graph.region?(layer_name) || raise ArgumentError.new("Unknown layer")
      current = @graph.machines.has_key?(layer_name) ? @graph.entry(layer, layer.initial_state) : current_state(layer_name)
      origin = transition.from
      source = @graph.leaf(layer, origin && origin != @graph.top(current) ? @graph.entry(layer, origin) : current)
      dest = @graph.leaf(layer, @graph.entry(layer, transition.to))
      amount = progress.clamp(0.0, 1.0)
      seconds = transition.duration * amount
      phase = source_phase || (transition.has_exit_time ? transition.exit_time : 0.0)
      raise ArgumentError.new("Invalid start phase") unless phase.finite? && phase >= 0
      start = phase * state_duration(source)
      LayerEvaluation.new(layer_name, dest.name, layer.weight, layer.additive?, layer.mask,
        sample_state(source, start + seconds * effective_speed(source)),
        sample_state(dest, destination_start(transition, phase, source, dest) + seconds * effective_speed(dest)), transition.amount(amount), transition.switch_at.to_f32)
    end

    def normalized_time(layer_name : String) : Float64
      layer = @graph.layers.find(&.name.==(layer_name)) || raise ArgumentError.new("Unknown layer")
      duration = state_duration(@graph.leaf(layer, current_state(layer_name)))
      duration > 0.0 ? state_time(layer_name) / duration : 1.0
    end

    # Evaluates the current blend weights and clip timestamps for every layer.
    def evaluate : Array(LayerEvaluation)
      @graph.layers.map do |layer|
        rt = @runtimes[layer.name]
        to_state = @graph.leaf(layer, rt.current)
        to_samples = sample_state(to_state, rt.elapsed)
        if out_name = rt.outgoing
          from_samples = sample_state(@graph.leaf(layer, out_name), rt.outgoing_elapsed)
          alpha = rt.fade_duration > 0.0 ? (rt.fade_elapsed / rt.fade_duration).clamp(0.0, 1.0).to_f32 : 1.0_f32
          alpha = rt.fade_rule.try(&.amount(alpha.to_f64)) || alpha
          LayerEvaluation.new(layer.name, rt.current, layer.weight, layer.additive?, layer.mask, from_samples, to_samples, alpha, rt.fade_rule.try(&.switch_at.to_f32) || 0.5_f32)
        else
          LayerEvaluation.new(layer.name, rt.current, layer.weight, layer.additive?, layer.mask, nil, to_samples, 1.0_f32)
        end
      end
    end

    private def advance_layer(layer : GraphLayer, rt : LayerRuntime, dt : Float64, fired : Array(FiredEvent)) : Nil
      state = @graph.leaf(layer, rt.current)
      unless rt.entered?
        emit_boundary(layer, rt.current, 0, true, rt.elapsed, fired)
        rt.entered = true
      end
      prev_time = rt.elapsed
      speed = effective_speed(state)
      rt.elapsed += dt * speed
      collect_state_events(layer.name, rt.current, state, prev_time, rt.elapsed, fired)

      if out_name = rt.outgoing
        rt.outgoing_elapsed += dt * effective_speed(@graph.leaf(layer, out_name))
        rt.fade_elapsed += dt
        if rt.fade_elapsed >= rt.fade_duration
          rt.outgoing = nil
          rt.fade_rule = nil
          rt.fade_elapsed = 0.0
          rt.fade_duration = 0.0
        end
      end

      try_transition(layer, rt, state, fired)
    end

    private def block_reason(rt : LayerRuntime, transition : Transition, normalized : Float64) : String?
      if active = rt.fade_rule
        return "locked" unless active.interruptible
        return "priority" if transition.priority < active.priority
      end
      return "exit time" if transition.has_exit_time && normalized < transition.exit_time
      transition.conditions.find { |cond| !cond.satisfied?(@parameters) }.try(&.parameter)
    end

    private def try_transition(layer : GraphLayer, rt : LayerRuntime, state : StateNode, fired : Array(FiredEvent)) : Nil
      duration = state_duration(state)
      normalized = duration > 0.0 ? rt.elapsed / duration : 1.0
      @graph.each_route(layer, rt.current) do |transition, index, prefix, depth|
        reason = block_reason(rt, transition, normalized)
        if @capacity > 0
          detail = reason ? "blocked: #{reason}" : "taken"
          @decisions << Decision.new(layer.name, index, rt.current, prefix + transition.to, detail)
        end
        next if reason
        rt.fade_rule = transition.duration > 0 ? transition : nil
        transition.conditions.each { |cond| @parameters.consume_trigger(cond.parameter) if cond.op.trigger? }
        if transition.duration > 0.0
          rt.outgoing = rt.current
          rt.outgoing_elapsed = rt.elapsed
          rt.fade_duration = transition.duration
          rt.fade_elapsed = 0.0
        else
          rt.outgoing = nil
          rt.fade_duration = 0.0
          rt.fade_elapsed = 0.0
        end
        change_state(layer, rt, state, transition, normalized, fired, prefix, depth)
        return
      end
    end

    private def change_state(layer, rt, state, transition, normalized, fired, prefix, depth)
      emit_boundary(layer, rt.current, depth, false, rt.elapsed, fired)
      @graph.remember(layer, rt.current, rt.resume)
      rt.current = @graph.entry(layer, prefix + transition.to, rt.resume)
      dest = @graph.leaf(layer, rt.current)
      rt.elapsed = destination_start(transition, normalized, state, dest)
      emit_boundary(layer, rt.current, depth, true, rt.elapsed, fired)
    end

    private def emit_boundary(layer, path, depth, entering, elapsed, fired)
      nodes = @graph.lineage(layer, path)
      nodes.reverse! unless entering
      nodes.each do |node, full_name, level|
        next if level < depth
        cue = entering ? node.on_enter : node.on_exit
        fired << FiredEvent.new(layer.name, full_name, cue, nil, elapsed, phase: entering ? "enter" : "exit") if cue
      end
    end

    private def resolve_clip(id : String) : String
      @overrides.fetch(id, id)
    end

    private def sample_state(state : StateNode, elapsed : Float64) : Array(ClipSample)
      weights = state.motion.evaluate(@parameters)
      weights.map do |entry|
        dur = @clip_durations[resolve_clip(entry.clip)]? || 0.0
        local_time = elapsed * time_scale(state, dur)
        sample_time = if dur > 0.0
                        state.motion.looping? ? (local_time % dur) : {local_time, dur}.min
                      else
                        elapsed
                      end
        ClipSample.new(resolve_clip(entry.clip), sample_time, entry.weight, state.motion.looping?)
      end
    end

    private def effective_speed(state : StateNode) : Float64
      weights = state.motion.evaluate(@parameters)
      return 1.0 if weights.empty?
      weights.sum { |entry| entry.speed * entry.weight }
    end

    private def time_scale(state : StateNode, duration : Float64) : Float64
      reference = state.motion.reference_clip.try { |id| @clip_durations[resolve_clip(id)]? }
      reference && reference > 0.0 && duration > 0.0 ? duration / reference : 1.0
    end

    private def state_duration(state : StateNode) : Float64
      if reference = state.motion.reference_clip.try { |id| @clip_durations[resolve_clip(id)]? }
        return reference
      end
      weights = state.motion.evaluate(@parameters)
      dominant = weights.max_by?(&.weight)
      return 1.0 unless dominant
      @clip_durations[resolve_clip(dominant.clip)]? || 1.0
    end

    private def collect_state_events(layer_name : String, path : String, state : StateNode, from : Float64, to : Float64,
                                     fired : Array(FiredEvent)) : Nil
      return if to <= from
      # One event source per layer during a blend prevents duplicate footfalls.
      dominant = state.motion.evaluate(@parameters).max_by?(&.weight) || return
      clip_events = @clips[resolve_clip(dominant.clip)]?.try(&.events)
      events = clip_events && !clip_events.empty? ? (state.events | clip_events) : state.events
      return if events.empty?
      dur = @clip_durations[resolve_clip(dominant.clip)]? || 1.0
      return if dur <= 0.0
      markers = events.select { |event| event.time + event.duration <= dur + PropertyClip::TIME_EPSILON }.flat_map(&.boundaries).map do |event|
        Marker.new({event.time, dur}.min.seconds, event)
      end
      return if markers.empty?
      track = EventTrack(ClipEvent).new(markers)
      mode = state.motion.looping? ? PlaybackMode::Loop : PlaybackMode::Once
      factor = time_scale(state, dur)
      track.crossed((from * factor).seconds, (to * factor).seconds, duration: dur.seconds, mode: mode).each do |marker|
        event = marker.value
        fired << FiredEvent.from_event(layer_name, path, event)
      end
    end
  end
end

require "./hierarchy"
