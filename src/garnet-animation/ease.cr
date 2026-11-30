module Garnet::Animation
  # :nodoc:
  EASE_BACK = 1.70158
  # :nodoc:
  EASE_BACK_IO = EASE_BACK * 1.525

  # Standard named easing curves.
  #
  # Symbols autocast where a parameter is typed `Ease`, so APIs read as
  # `ease: :out_cubic`. Inputs clamp to `0.0..1.0`; `Back` and `Elastic`
  # curves deliberately overshoot that range on output.
  #
  # ```
  # Garnet::Animation::Ease::OutCubic.apply(0.5) # => 0.875
  # Garnet::Animation::Ease.parse("in_out_sine")   # => Ease::InOutSine
  # ```
  enum Ease
    Linear
    # Jumps to the end value when the amount reaches 1.
    Step
    InSine
    OutSine
    InOutSine
    InQuad
    OutQuad
    InOutQuad
    InCubic
    OutCubic
    InOutCubic
    InQuart
    OutQuart
    InOutQuart
    InQuint
    OutQuint
    InOutQuint
    InExpo
    OutExpo
    InOutExpo
    InCirc
    OutCirc
    InOutCirc
    InBack
    OutBack
    InOutBack
    InElastic
    OutElastic
    InOutElastic
    InBounce
    OutBounce
    InOutBounce
    # Hermite `3t² - 2t³`, the classic shader `smoothstep`.
    Smoothstep
    # Ken Perlin's `6t⁵ - 15t⁴ + 10t³`, with zero second derivative at the ends.
    Smootherstep

    # Maps a linear progress *amount* to eased progress.
    def apply(amount : Float64) : Float64
      t = amount.clamp(0.0, 1.0)
      case self
      in .linear?        then t
      in .step?          then t >= 1.0 ? 1.0 : 0.0
      in .in_sine?       then 1.0 - ::Math.cos(t * ::Math::PI / 2)
      in .out_sine?      then ::Math.sin(t * ::Math::PI / 2)
      in .in_out_sine?   then -(::Math.cos(::Math::PI * t) - 1.0) / 2
      in .in_quad?       then t * t
      in .out_quad?      then 1.0 - (1.0 - t) * (1.0 - t)
      in .in_out_quad?   then t < 0.5 ? 2 * t * t : 1.0 - (-2 * t + 2) ** 2 / 2
      in .in_cubic?      then t * t * t
      in .out_cubic?     then 1.0 - (1.0 - t) ** 3
      in .in_out_cubic?  then t < 0.5 ? 4 * t * t * t : 1.0 - (-2 * t + 2) ** 3 / 2
      in .in_quart?      then t ** 4
      in .out_quart?     then 1.0 - (1.0 - t) ** 4
      in .in_out_quart?  then t < 0.5 ? 8 * t ** 4 : 1.0 - (-2 * t + 2) ** 4 / 2
      in .in_quint?      then t ** 5
      in .out_quint?     then 1.0 - (1.0 - t) ** 5
      in .in_out_quint?  then t < 0.5 ? 16 * t ** 5 : 1.0 - (-2 * t + 2) ** 5 / 2
      in .in_expo?       then t <= 0.0 ? 0.0 : 2.0 ** (10 * t - 10)
      in .out_expo?      then t >= 1.0 ? 1.0 : 1.0 - 2.0 ** (-10 * t)
      in .in_out_expo?
        if t <= 0.0
          0.0
        elsif t >= 1.0
          1.0
        elsif t < 0.5
          2.0 ** (20 * t - 10) / 2
        else
          (2.0 - 2.0 ** (-20 * t + 10)) / 2
        end
      in .in_circ?      then 1.0 - ::Math.sqrt(1.0 - t * t)
      in .out_circ?     then ::Math.sqrt(1.0 - (t - 1.0) ** 2)
      in .in_out_circ?
        t < 0.5 ? (1.0 - ::Math.sqrt(1.0 - (2 * t) ** 2)) / 2 : (::Math.sqrt(1.0 - (-2 * t + 2) ** 2) + 1.0) / 2
      in .in_back?     then (EASE_BACK + 1) * t ** 3 - EASE_BACK * t * t
      in .out_back?    then 1.0 + (EASE_BACK + 1) * (t - 1.0) ** 3 + EASE_BACK * (t - 1.0) ** 2
      in .in_out_back?
        if t < 0.5
          ((2 * t) ** 2 * ((EASE_BACK_IO + 1) * 2 * t - EASE_BACK_IO)) / 2
        else
          ((2 * t - 2) ** 2 * ((EASE_BACK_IO + 1) * (t * 2 - 2) + EASE_BACK_IO) + 2) / 2
        end
      in .in_elastic?
        return t if t <= 0.0 || t >= 1.0
        -(2.0 ** (10 * t - 10)) * ::Math.sin((t * 10 - 10.75) * (2 * ::Math::PI / 3))
      in .out_elastic?
        return t if t <= 0.0 || t >= 1.0
        2.0 ** (-10 * t) * ::Math.sin((t * 10 - 0.75) * (2 * ::Math::PI / 3)) + 1.0
      in .in_out_elastic?
        return t if t <= 0.0 || t >= 1.0
        c5 = 2 * ::Math::PI / 4.5
        if t < 0.5
          -(2.0 ** (20 * t - 10) * ::Math.sin((20 * t - 11.125) * c5)) / 2
        else
          2.0 ** (-20 * t + 10) * ::Math.sin((20 * t - 11.125) * c5) / 2 + 1.0
        end
      in .in_bounce?     then 1.0 - Ease.bounce(1.0 - t)
      in .out_bounce?    then Ease.bounce(t)
      in .in_out_bounce? then t < 0.5 ? (1.0 - Ease.bounce(1.0 - 2 * t)) / 2 : (1.0 + Ease.bounce(2 * t - 1.0)) / 2
      in .smoothstep?    then t * t * (3.0 - 2.0 * t)
      in .smootherstep?  then t * t * t * (t * (t * 6.0 - 15.0) + 10.0)
      end
    end

    # Returns a shared `Easing` instance for use in `Keyframe` and `Tween`.
    def easing : Easing
      NamedEasing.for(self)
    end

    # :nodoc:
    def self.bounce(t : Float64) : Float64
      n1 = 7.5625
      d1 = 2.75
      if t < 1 / d1
        n1 * t * t
      elsif t < 2 / d1
        t -= 1.5 / d1
        n1 * t * t + 0.75
      elsif t < 2.5 / d1
        t -= 2.25 / d1
        n1 * t * t + 0.9375
      else
        t -= 2.625 / d1
        n1 * t * t + 0.984375
      end
    end
  end

  # An `Easing` backed by a named `Ease` curve. Obtain one with `Ease#easing`.
  class NamedEasing < Easing
    getter ease : Ease

    @@instances : Array(NamedEasing) = Ease.values.map { |ease| new(ease) }

    # Returns the shared instance for *ease*.
    def self.for(ease : Ease) : NamedEasing
      @@instances[ease.value]
    end

    private def initialize(@ease : Ease)
    end

    def transform(amount : Float64) : Float64
      @ease.apply(amount)
    end
  end
end
