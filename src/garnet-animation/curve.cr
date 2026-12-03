require "json"

module Garnet::Animation
  # How a `Curve` moves from one key to the next.
  enum CurveInterpolation
    # Holds the key's value until the next key.
    Constant
    # A straight line to the next key.
    Linear
    # A cubic Bezier through the key's out tangent and the next key's in tangent.
    Bezier
  end

  # How a `CurveKey`'s tangents are chosen.
  enum TangentMode
    # Smooth slopes from the neighbouring keys, clamped so the curve never
    # overshoots them (flat at the ends and at local extremes).
    Auto
    # Zero slope on both sides.
    Flat
    # Slopes that point straight at the previous and next keys.
    Linear
    # Stored slopes, kept equal on both sides by editors.
    Aligned
    # Stored slopes, independent on each side ("broken" tangents).
    Free

    # Whether the key's stored `in_slope` and `out_slope` are used.
    def stored? : Bool
      aligned? || free?
    end
  end

  # One key of a scalar `Curve`, in absolute time (seconds) and value units.
  #
  # Tangents are weighted: `out_weight` is how far the out handle reaches
  # toward the next key, as a fraction of the segment's duration (`0..1`),
  # and `in_weight` is the same toward the previous key. A slope is the
  # tangent's value change per second. The defaults (`1/3` weights) give
  # the classic Hermite shape.
  record CurveKey,
    time : Float64,
    value : Float64,
    interpolation : CurveInterpolation = CurveInterpolation::Bezier,
    tangent_mode : TangentMode = TangentMode::Auto,
    in_slope : Float64 = 0.0,
    out_slope : Float64 = 0.0,
    in_weight : Float64 = 1.0 / 3.0,
    out_weight : Float64 = 1.0 / 3.0 do
    def to_json_any : JSON::Any
      JSON::Any.new({
        "time"          => JSON::Any.new(time),
        "value"         => JSON::Any.new(value),
        "interpolation" => JSON::Any.new(interpolation.to_s.underscore),
        "tangent_mode"  => JSON::Any.new(tangent_mode.to_s.underscore),
        "in_slope"      => JSON::Any.new(in_slope),
        "out_slope"     => JSON::Any.new(out_slope),
        "in_weight"     => JSON::Any.new(in_weight),
        "out_weight"    => JSON::Any.new(out_weight),
      })
    end

    # Reads a key written by `#to_json_any`; only `time` and `value` are required.
    def self.from_json_any(node : JSON::Any) : self
      obj = node.as_h? || raise ArgumentError.new("Curve key must be a JSON object")
      number = ->(name : String, default : Float64?) do
        if raw = obj[name]?
          raw.as_f? || raw.as_i64?.try(&.to_f64) || raise ArgumentError.new("Curve key #{name} must be a number")
        else
          default || raise ArgumentError.new("Curve key requires #{name}")
        end
      end
      interpolation = obj["interpolation"]?.try { |raw| parse_enum(CurveInterpolation, raw, "interpolation") } || CurveInterpolation::Bezier
      mode = obj["tangent_mode"]?.try { |raw| parse_enum(TangentMode, raw, "tangent_mode") } || TangentMode::Auto
      new(number.call("time", nil), number.call("value", nil), interpolation, mode,
        number.call("in_slope", 0.0), number.call("out_slope", 0.0),
        number.call("in_weight", 1.0 / 3.0), number.call("out_weight", 1.0 / 3.0))
    end

    private def self.parse_enum(type : T.class, raw : JSON::Any, name : String) : T forall T
      text = raw.as_s? || raise ArgumentError.new("Curve key #{name} must be a string")
      type.parse?(text) || raise ArgumentError.new("Unknown curve key #{name} #{text.inspect}")
    end
  end

  # A scalar animation curve: keys at strictly increasing times, each with its
  # own interpolation to the next key and weighted Bezier tangents.
  #
  # Before the first key and after the last the curve holds the end values.
  #
  # ```
  # curve = Garnet::Animation::Curve.new([
  #   Garnet::Animation::CurveKey.new(0.0, 0.0),
  #   Garnet::Animation::CurveKey.new(1.0, 10.0, tangent_mode: :flat),
  # ])
  # curve.sample(0.5) # => 5.0
  # ```
  class Curve
    getter keys : Array(CurveKey)
    @in_slopes : Array(Float64)
    @out_slopes : Array(Float64)

    def initialize(keys : Enumerable(CurveKey))
      @keys = keys.to_a.sort_by(&.time)
      @keys.each do |key|
        unless {key.time, key.value, key.in_slope, key.out_slope, key.in_weight, key.out_weight}.all?(&.finite?)
          raise ArgumentError.new("Curve keys must be finite")
        end
        unless 0.0 <= key.in_weight <= 1.0 && 0.0 <= key.out_weight <= 1.0
          raise ArgumentError.new("Curve tangent weights must be within 0..1")
        end
      end
      @keys.each_cons_pair do |left, right|
        raise ArgumentError.new("Curve key times must be strictly increasing") unless left.time < right.time
      end
      @in_slopes = Array(Float64).new(@keys.size, 0.0)
      @out_slopes = Array(Float64).new(@keys.size, 0.0)
      @keys.each_index { |index| resolve(index) }
    end

    def empty? : Bool
      @keys.empty?
    end

    def size : Int32
      @keys.size
    end

    # The incoming slope (value per second) the curve uses at key *index*,
    # after applying its `TangentMode`.
    def in_slope(index : Int32) : Float64
      @in_slopes[index]
    end

    # The outgoing slope the curve uses at key *index*. See `#in_slope`.
    def out_slope(index : Int32) : Float64
      @out_slopes[index]
    end

    # The in tangent handle of key *index* as `{time, value}`, or `nil` for
    # the first key. Its length follows the key's `in_weight`.
    def in_handle(index : Int32) : Tuple(Float64, Float64)?
      return if index <= 0
      key = @keys[index]
      reach = (key.time - @keys[index - 1].time) * key.in_weight
      {key.time - reach, key.value - @in_slopes[index] * reach}
    end

    # The out tangent handle of key *index* as `{time, value}`, or `nil` for
    # the last key. Its length follows the key's `out_weight`.
    def out_handle(index : Int32) : Tuple(Float64, Float64)?
      return if index >= @keys.size - 1
      key = @keys[index]
      reach = (@keys[index + 1].time - key.time) * key.out_weight
      {key.time + reach, key.value + @out_slopes[index] * reach}
    end

    # The curve's value at *time* seconds; `0.0` when there are no keys.
    def sample(time : Float64) : Float64
      return 0.0 if @keys.empty?
      first, last = @keys.first, @keys.last
      return first.value if time <= first.time
      return last.value if time >= last.time
      right = @keys.bsearch_index { |key| key.time > time } || @keys.size - 1
      segment(right - 1, time)
    end

    # The smallest and largest values the curve takes between *from* and *to*
    # (including Bezier overshoot), or `nil` without keys. Used to frame a view.
    def value_range(from : Float64 = -Float64::INFINITY, to : Float64 = Float64::INFINITY) : Tuple(Float64, Float64)?
      return if @keys.empty?
      low, high = Float64::INFINITY, -Float64::INFINITY
      cover = ->(value : Float64) { low = {low, value}.min; high = {high, value}.max }
      start = {from, @keys.first.time}.max
      finish = {to, @keys.last.time}.min
      cover.call(sample(start))
      cover.call(sample(finish))
      @keys.each_with_index do |key, index|
        cover.call(key.value) if start <= key.time <= finish
        next if index == @keys.size - 1 || !key.interpolation.bezier?
        right = @keys[index + 1]
        next if right.time < start || key.time > finish
        steps = 24
        (1...steps).each do |step|
          time = key.time + (right.time - key.time) * step / steps
          cover.call(sample(time)) if start <= time <= finish
        end
      end
      {low, high}
    end

    def to_json_any : JSON::Any
      JSON::Any.new(@keys.map(&.to_json_any))
    end

    def self.from_json_any(node : JSON::Any) : self
      entries = node.as_a? || raise ArgumentError.new("Curve must be a JSON array of keys")
      new(entries.map { |entry| CurveKey.from_json_any(entry) })
    end

    private def segment(index : Int32, time : Float64) : Float64
      left, right = @keys[index], @keys[index + 1]
      span = right.time - left.time
      case left.interpolation
      in .constant? then left.value
      in .linear?   then left.value + (right.value - left.value) * (time - left.time) / span
      in .bezier?
        x1 = left.time + span * left.out_weight
        y1 = left.value + @out_slopes[index] * span * left.out_weight
        x2 = right.time - span * right.in_weight
        y2 = right.value - @in_slopes[index + 1] * span * right.in_weight
        parameter = solve(time, left.time, x1, x2, right.time)
        bezier(parameter, left.value, y1, y2, right.value)
      end
    end

    # Weights within 0..1 keep the time coordinate monotonic, so bisection
    # finds the unique parameter deterministically.
    private def solve(time : Float64, x0 : Float64, x1 : Float64, x2 : Float64, x3 : Float64) : Float64
      lower, upper = 0.0, 1.0
      parameter = (time - x0) / (x3 - x0)
      48.times do
        parameter = (lower + upper) * 0.5
        if bezier(parameter, x0, x1, x2, x3) < time
          lower = parameter
        else
          upper = parameter
        end
      end
      parameter
    end

    private def bezier(t : Float64, p0 : Float64, p1 : Float64, p2 : Float64, p3 : Float64) : Float64
      u = 1.0 - t
      u * u * u * p0 + 3.0 * u * u * t * p1 + 3.0 * u * t * t * p2 + t * t * t * p3
    end

    private def resolve(index : Int32) : Nil
      key = @keys[index]
      previous = index > 0 ? @keys[index - 1] : nil
      following = index < @keys.size - 1 ? @keys[index + 1] : nil
      before = previous.try { |left| (key.value - left.value) / (key.time - left.time) }
      after = following.try { |right| (right.value - key.value) / (right.time - key.time) }
      @in_slopes[index], @out_slopes[index] = case key.tangent_mode
                                              in .flat?   then {0.0, 0.0}
                                              in .linear? then {before || after || 0.0, after || before || 0.0}
                                              in .aligned?, .free?
                                                {key.in_slope, key.out_slope}
                                              in .auto?
                                                slope = auto_slope(before, after, previous, following)
                                                {slope, slope}
                                              end
    end

    # A Catmull-Rom slope, flat at the ends and at local extremes and limited
    # (Fritsch-Carlson) so a segment never overshoots its keys.
    private def auto_slope(before : Float64?, after : Float64?, previous : CurveKey?, following : CurveKey?) : Float64
      return 0.0 unless before && after && previous && following
      return 0.0 if before * after <= 0.0
      slope = (following.value - previous.value) / (following.time - previous.time)
      limit = 3.0 * {before.abs, after.abs}.min
      slope.clamp(-limit, limit)
    end
  end
end
