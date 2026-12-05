require "./garnet-animation/event_track"

module Garnet::Animation
  enum PlaybackMode
    Once
    Loop
    PingPong
  end

  # Represents a seekable animation measured in `Time::Span`.
  #
  # Call `#reset` to seek to zero. Composite animations use the same clock as
  # their children.
  abstract class Automation
    abstract def duration : Time::Span
    abstract def seek(time : Time::Span) : Nil

    def reset : Nil
      seek(Time::Span.zero)
    end
  end

  abstract class Easing
    abstract def transform(amount : Float64) : Float64
  end

  class Linear < Easing
    INSTANCE = new

    def self.instance : self
      INSTANCE
    end

    private def initialize
    end

    def transform(amount : Float64) : Float64
      amount.clamp(0.0, 1.0)
    end
  end

  class Hold < Easing
    INSTANCE = new

    def self.instance : self
      INSTANCE
    end

    private def initialize
    end

    def transform(amount : Float64) : Float64
      amount >= 1.0 ? 1.0 : 0.0
    end
  end

  class CubicBezier < Easing
    def initialize(@x1 : Float64, @y1 : Float64, @x2 : Float64, @y2 : Float64)
      values = {@x1, @y1, @x2, @y2}
      raise ArgumentError.new("Bezier control points must be finite") unless values.all?(&.finite?)
      raise ArgumentError.new("Bezier time controls must be within 0..1") unless (0.0..1.0).includes?(@x1) && (0.0..1.0).includes?(@x2)
    end

    def transform(amount : Float64) : Float64
      return 0.0 if amount <= 0.0
      return 1.0 if amount >= 1.0

      # The x controls are monotonic, so bisection is stable even for flat
      # endpoint derivatives and gives deterministic results across platforms.
      lower = 0.0
      upper = 1.0
      parameter = amount
      40.times do
        parameter = (lower + upper) * 0.5
        x = coordinate(parameter, @x1, @x2)
        if x < amount
          lower = parameter
        else
          upper = parameter
        end
      end
      coordinate(parameter, @y1, @y2)
    end

    private def coordinate(t : Float64, first : Float64, second : Float64) : Float64
      inverse = 1.0 - t
      3.0 * inverse * inverse * t * first + 3.0 * inverse * t * t * second + t * t * t
    end
  end

  struct Keyframe(T)
    getter time : Time::Span
    getter value : T
    getter easing : Easing

    def initialize(@time, @value, @easing = Linear.instance)
    end
  end

  class Track(T)
    @keyframes : Array(Keyframe(T))

    def initialize(keyframes : Enumerable(Keyframe(T)), &@interpolate : T, T, Float64 -> T)
      @keyframes = keyframes.to_a.dup
      raise ArgumentError.new("An animation track requires at least one keyframe") if @keyframes.empty?
      @keyframes.each_cons_pair do |left, right|
        raise ArgumentError.new("Keyframe times must be strictly increasing") unless left.time < right.time
      end
    end

    def sample(time : Time::Span) : T
      return @keyframes.first.value if time <= @keyframes.first.time
      return @keyframes.last.value if time >= @keyframes.last.time

      right_index = @keyframes.index { |keyframe| keyframe.time > time }.not_nil!
      left = @keyframes[right_index - 1]
      right = @keyframes[right_index]
      elapsed = (time - left.time).total_nanoseconds.to_f64
      duration = (right.time - left.time).total_nanoseconds.to_f64
      amount = left.easing.transform(elapsed / duration)
      @interpolate.call(left.value, right.value, amount)
    end

    def end_time : Time::Span
      @keyframes.last.time
    end

    # Returns a `Binding` that samples this track at *timeline*'s time,
    # resampling only when the timeline's `Timeline#revision` changes.
    def bind(timeline : Timeline) : Binding(T)
      Binding(T).new(self, timeline)
    end
  end

  # A track sampled at a timeline's current time.
  #
  # Pull-based: `#value` compares the timeline's revision with the one it last
  # sampled at and resamples only when they differ. `#revision` increments when
  # the sampled value changes, so a system can cache work derived from it.
  #
  # ```
  # x = track.bind(timeline)
  # timeline.play
  # timeline.advance(16.milliseconds)
  # sprite.x = x.value
  # ```
  class Binding(T)
    getter track : Track(T)
    getter timeline : Timeline
    @value : T
    @sampled_at : UInt64
    @revision = 0_u64

    def initialize(@track : Track(T), @timeline : Timeline)
      @value = @track.sample(@timeline.time)
      @sampled_at = @timeline.revision
    end

    # The track's value at the timeline's current time.
    def value : T
      refresh
      @value
    end

    # Increments each time the sampled value changes.
    def revision : UInt64
      refresh
      @revision
    end

    private def refresh : Nil
      return if @sampled_at == @timeline.revision
      @sampled_at = @timeline.revision
      next_value = @track.sample(@timeline.time)
      return if next_value == @value
      @value = next_value
      @revision &+= 1
    end
  end

  module Tracks
    def self.float32(keyframes : Enumerable(Keyframe(Float32))) : Track(Float32)
      Track(Float32).new(keyframes) { |from, to, amount| from + (to - from) * amount.to_f32 }
    end

    def self.float64(keyframes : Enumerable(Keyframe(Float64))) : Track(Float64)
      Track(Float64).new(keyframes) { |from, to, amount| from + (to - from) * amount }
    end
  end

  # An owner-driven automation that holds its current value. It has no clock
  # or scheduler of its own.
  #
  # Read `#value` after advancing; `#revision` increments whenever the value
  # changes, so callers can skip work when it didn't. Use `ValueTween` to push
  # each sample into another object instead.
  class Tween(T) < Automation
    getter elapsed : Time::Span
    getter duration : Time::Span
    # The value at `#elapsed`.
    getter value : T
    # Increments each time `#value` changes.
    getter revision = 0_u64

    def initialize(from : T, to : T,
                   @duration : Time::Span, easing : Easing = Linear.instance,
                   &interpolate : T, T, Float64 -> T)
      raise ArgumentError.new("Tween duration must be positive") unless @duration > Time::Span.zero
      @track = Track(T).new([
        Keyframe.new(Time::Span.zero, from, easing),
        Keyframe.new(@duration, to),
      ], &interpolate)
      @elapsed = Time::Span.zero
      @value = from
    end

    def advance(delta : Time::Span) : Nil
      raise ArgumentError.new("Tween advancement cannot be negative") if delta < Time::Span.zero
      seek(@elapsed + delta)
    end

    def seek(time : Time::Span) : Nil
      @elapsed = time.clamp(Time::Span.zero, @duration)
      next_value = @track.sample(@elapsed)
      return if next_value == @value
      @value = next_value
      @revision &+= 1
    end

    def reset : Nil
      seek(Time::Span.zero)
    end

    def finished? : Bool
      @elapsed >= @duration
    end
  end

  # Explicit owner-driven clock shared by any number of bound tracks.
  #
  # `#time` is a plain value; `#revision` increments whenever it changes, so
  # `Binding`s and systems resample only after the timeline moved.
  class Timeline
    getter time : Time::Span = Time::Span.zero
    # Increments each time `#time` changes.
    getter revision = 0_u64
    getter duration : Time::Span
    getter mode : PlaybackMode
    getter? playing = false

    @phase_nanoseconds = 0_i64
    @automations = [] of Automation

    def initialize(@duration : Time::Span, @mode = PlaybackMode::Once)
      raise ArgumentError.new("Timeline duration must be positive") unless @duration > Time::Span.zero
    end

    def initialize(automation : Automation, @mode = PlaybackMode::Once)
      initialize(automation.duration, @mode)
      @automations << automation
    end

    def attach(automation : Automation) : self
      @automations << automation
      automation.seek(@time.clamp(Time::Span.zero, automation.duration))
      self
    end

    def play : Nil
      @playing = true
    end

    def pause : Nil
      @playing = false
    end

    def reset : Nil
      @phase_nanoseconds = 0_i64
      publish(0_i64)
    end

    def seek(value : Time::Span) : Nil
      nanoseconds = value.total_nanoseconds.to_i64.clamp(0_i64, @duration.total_nanoseconds.to_i64)
      @phase_nanoseconds = nanoseconds
      publish(nanoseconds)
    end

    def advance(delta : Time::Span) : Nil
      raise ArgumentError.new("Timeline advancement cannot be negative") if delta < Time::Span.zero
      return unless @playing

      duration_ns = @duration.total_nanoseconds.to_i64
      @phase_nanoseconds += delta.total_nanoseconds.to_i64
      case @mode
      when .once?
        if @phase_nanoseconds >= duration_ns
          @phase_nanoseconds = duration_ns
          @playing = false
        end
        publish(@phase_nanoseconds)
      when .loop?
        @phase_nanoseconds %= duration_ns
        publish(@phase_nanoseconds)
      when .ping_pong?
        cycle = duration_ns * 2
        @phase_nanoseconds %= cycle
        visible = @phase_nanoseconds <= duration_ns ? @phase_nanoseconds : cycle - @phase_nanoseconds
        publish(visible)
      end
    end

    def advance(delta : Time::Span, events : EventTrack(T)) : Array(Marker(T)) forall T
      raise ArgumentError.new("Timeline advancement cannot be negative") if delta < Time::Span.zero
      return [] of Marker(T) unless playing?

      from = Time::Span.new(nanoseconds: @phase_nanoseconds)
      crossed = events.crossed(from, from + delta, duration: duration, mode: mode)
      advance(delta)
      crossed
    end

    private def publish(nanoseconds : Int64) : Nil
      value = Time::Span.new(nanoseconds: nanoseconds)
      unless value == @time
        @time = value
        @revision &+= 1
      end
      @automations.each { |automation| automation.seek(value.clamp(Time::Span.zero, automation.duration)) }
    end
  end

  class Sequence < Automation
    getter duration : Time::Span

    def initialize(automations : Enumerable(Automation))
      @automations = automations.to_a.dup
      raise ArgumentError.new("A sequence requires at least one automation") if @automations.empty?
      @duration = @automations.reduce(Time::Span.zero) { |total, automation| total + automation.duration }
    end

    def seek(time : Time::Span) : Nil
      position = time.clamp(Time::Span.zero, @duration)
      if position >= @duration
        @automations.each { |automation| automation.seek(automation.duration) }
        return
      end

      offset = Time::Span.zero
      active = 0
      @automations.each_with_index do |automation, index|
        break if position < offset + automation.duration
        offset += automation.duration
        active = index + 1
      end
      @automations[(active + 1)..]?.try(&.reverse_each { |automation| automation.reset })
      @automations[0...active].each { |automation| automation.seek(automation.duration) }
      @automations[active].seek(position - offset)
    end
  end

  class Parallel < Automation
    getter duration : Time::Span

    def initialize(automations : Enumerable(Automation))
      @automations = automations.to_a.dup
      raise ArgumentError.new("A parallel group requires at least one automation") if @automations.empty?
      @duration = @automations.max_of(&.duration)
    end

    def seek(time : Time::Span) : Nil
      position = time.clamp(Time::Span.zero, @duration)
      @automations.each { |automation| automation.seek(position.clamp(Time::Span.zero, automation.duration)) }
    end
  end

  class Repeat < Automation
    getter duration : Time::Span

    def initialize(@automation : Automation, @count : Int32)
      raise ArgumentError.new("Repeat count must be positive") unless @count > 0
      @duration = @automation.duration * @count
    end

    def seek(time : Time::Span) : Nil
      position = time.clamp(Time::Span.zero, @duration)
      if position >= @duration
        @automation.seek(@automation.duration)
      else
        local = position.total_nanoseconds.to_i64 % @automation.duration.total_nanoseconds.to_i64
        @automation.seek(Time::Span.new(nanoseconds: local))
      end
    end
  end
end

require "./garnet-animation/ease"
require "./garnet-animation/interpolation"
require "./garnet-animation/curve"
require "./garnet-animation/property_clip"
require "./garnet-animation/clip_edits"
require "./garnet-animation/graph"
require "./garnet-animation/reflect"
