require "./spec_helper"

describe Garnet::Animation::EventTrack(Symbol) do
  it "reports crossed markers in order during loop and ping-pong playback" do
    track = Garnet::Animation::EventTrack(Symbol).new([
      Garnet::Animation::Marker.new(250.milliseconds, :step),
      Garnet::Animation::Marker.new(750.milliseconds, :land),
    ])
    track.crossed(500.milliseconds, 2.seconds, duration: 1.second, mode: :loop).map(&.value).should eq([:land, :step, :land])
    track.crossed(500.milliseconds, 2.seconds, duration: 1.second, mode: :ping_pong).map(&.value).should eq([:land, :land, :step])
  end

  it "reports timeline events while playing and skips them when paused or seeking" do
    track = Garnet::Animation::EventTrack(Symbol).new([Garnet::Animation::Marker.new(250.milliseconds, :step)])
    timeline = Garnet::Animation::Timeline.new(1.second, :loop)
    timeline.advance(500.milliseconds, track).should be_empty
    timeline.seek(750.milliseconds)
    timeline.play
    timeline.advance(1500.milliseconds, track).map(&.value).should eq([:step, :step])
    timeline.time.get.should eq(250.milliseconds)
    timeline.advance(1.millisecond, track).should be_empty
  end
end
