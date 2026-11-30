module Garnet::Animation
  record Marker(T), time : Time::Span, value : T

  # Receives unwrapped playhead time so a caller can report each crossed marker
  # even when a frame spans several playback boundaries.
  class EventTrack(T)
    @markers : Array(Marker(T))

    def initialize(markers : Enumerable(Marker(T)))
      @markers = markers.to_a.map_with_index { |marker, index| {marker, index} }
        .sort_by { |(marker, index)| {marker.time, index} }.map(&.[0])
      if @markers.any? { |marker| marker.time < Time::Span.zero }
        raise ArgumentError.new("Animation event times must be nonnegative")
      end
    end

    # The interval is (from, to]. A seek does not dispatch anything by itself.
    def crossed(from : Time::Span, to : Time::Span, *, duration : Time::Span,
                mode : PlaybackMode = PlaybackMode::Once) : Array(Marker(T))
      unless Time::Span.zero <= from <= to && duration > Time::Span.zero && @markers.all? { |marker| marker.time <= duration }
        raise ArgumentError.new("Invalid animation event interval or clip duration")
      end
      result = [] of Marker(T)
      return result if @markers.empty? || from == to

      if mode.once?
        @markers.each { |marker| result << marker if from < marker.time <= to }
        return result
      end
      length = ticks(duration)
      cycle = mode.ping_pong? ? length * 2 : length
      first, last = ticks(from), ticks(to)
      base = first - first % cycle
      while base <= last
        @markers.each do |marker|
          event = base + ticks(marker.time)
          result << marker if first < event <= last
        end
        if mode.ping_pong?
          @markers.reverse_each do |marker|
            next if marker.time.zero? || marker.time == duration
            event = base + cycle - ticks(marker.time)
            result << marker if first < event <= last
          end
        end
        base += cycle
      end
      result
    end

    private def ticks(time : Time::Span) : Int128
      time.to_i.to_i128 * 1_000_000_000 + time.nanoseconds
    end
  end
end
