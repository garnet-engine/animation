module Garnet::Animation
  # Interpolates between *from* and *to* by *amount* (0 is *from*, 1 is *to*).
  #
  # *amount* is not clamped, so overshooting easings extrapolate. Supported:
  #
  # - floats, returning the same float type;
  # - integers, rounding to the nearest value of the same integer type;
  # - types with `slerp(other, Float32)`, such as `Garnet::Math::Quaternion`;
  # - types with `lerp(other, Float32)`, such as `Garnet::Color`;
  # - types with `+`, `-` and `* Float32`, such as `Garnet::Math::Vec2`.
  #
  # Give a custom value type a `lerp(other : self, amount : Float32) : self`
  # method to make it tweenable.
  def self.lerp(from : Float32, to : Float32, amount : Float64) : Float32
    from + (to - from) * amount.to_f32
  end

  # :ditto:
  def self.lerp(from : Float64, to : Float64, amount : Float64) : Float64
    from + (to - from) * amount
  end

  # :ditto:
  def self.lerp(from : T, to : T, amount : Float64) : T forall T
    {% if T < Int %}
      T.new((from.to_f64 + (to.to_f64 - from.to_f64) * amount).round)
    {% else %}
      if from.responds_to?(:slerp)
        from.slerp(to, amount.to_f32)
      elsif from.responds_to?(:lerp)
        from.lerp(to, amount.to_f32)
      else
        from + (to - from) * amount.to_f32
      end
    {% end %}
  end

  # Returns where *value* lies between *from* and *to*, as an unclamped fraction.
  #
  # Returns 0.0 when *from* equals *to*.
  def self.inverse_lerp(from : Number, to : Number, value : Number) : Float64
    span = to.to_f64 - from.to_f64
    span == 0 ? 0.0 : (value.to_f64 - from.to_f64) / span
  end

  # Maps *value* from the range *from_min..from_max* onto *to_min..to_max*, unclamped.
  def self.remap(value : Number, from_min : Number, from_max : Number, to_min : Number, to_max : Number) : Float64
    to_min.to_f64 + (to_max.to_f64 - to_min.to_f64) * inverse_lerp(from_min, from_max, value)
  end

  # Hermite interpolation of *value* between the edges, clamped to 0..1, as in GLSL.
  def self.smoothstep(edge0 : Number, edge1 : Number, value : Number) : Float64
    Ease::Smoothstep.apply(inverse_lerp(edge0, edge1, value))
  end

  # Like `smoothstep`, with zero first and second derivatives at the edges.
  def self.smootherstep(edge0 : Number, edge1 : Number, value : Number) : Float64
    Ease::Smootherstep.apply(inverse_lerp(edge0, edge1, value))
  end

  module Tracks
    # Builds a track that interpolates with `Animation.lerp`, for any supported value type.
    def self.lerp(keyframes : Enumerable(Keyframe(T))) : Track(T) forall T
      Track(T).new(keyframes) { |from, to, amount| Animation.lerp(from, to, amount) }
    end
  end

  # An owner-driven automation that passes each sample to a block instead of
  # holding it like `Tween`.
  #
  # Use it to drive plain objects, ECS components or engine handles from a
  # `Timeline`, `Sequence` or `Parallel`.
  #
  # ```
  # tween = Garnet::Animation::ValueTween.new(0_f32, 1_f32, 300.milliseconds, Garnet::Animation::Ease::OutCubic.easing) do |alpha|
  #   sprite.alpha = alpha
  # end
  # tween.advance(150.milliseconds)
  # ```
  class ValueTween(T) < Automation
    getter elapsed : Time::Span
    getter duration : Time::Span

    # Creates a tween from *from* to *to* interpolated with `Animation.lerp`.
    # The block receives each sampled value, starting with *from*.
    def self.new(from : T, to : T, duration : Time::Span, easing : Easing = Linear.instance, &apply : T ->)
      new(from, to, duration, easing, apply) { |a, b, amount| Animation.lerp(a, b, amount) }
    end

    # Creates a tween with a custom interpolation function.
    def initialize(from : T, to : T, @duration : Time::Span, easing : Easing, @apply : T ->, &interpolate : T, T, Float64 -> T)
      raise ArgumentError.new("Tween duration must be positive") unless @duration > Time::Span.zero
      @track = Track(T).new([Keyframe.new(Time::Span.zero, from, easing), Keyframe.new(@duration, to)], &interpolate)
      @elapsed = Time::Span.zero
      @apply.call(from)
    end

    # Moves the playhead forward by *delta* and applies the sampled value.
    def advance(delta : Time::Span) : Nil
      raise ArgumentError.new("Tween advancement cannot be negative") if delta < Time::Span.zero
      seek(@elapsed + delta)
    end

    def seek(time : Time::Span) : Nil
      @elapsed = time.clamp(Time::Span.zero, @duration)
      @apply.call(@track.sample(@elapsed))
    end

    # Reports whether the playhead reached the end.
    def finished? : Bool
      @elapsed >= @duration
    end
  end
end
