require "./spec_helper"

module Garnet::AnimationSpec
  describe Garnet::Animation::Timeline do
    it "publishes explicit time and stops at the end in once mode" do
      timeline = Garnet::Animation::Timeline.new(1.second)
      observed = [] of Time::Span
      watch = Garnet::Signals.watch(timeline.time) { |value, _previous| observed << value }

      timeline.play
      timeline.advance(400.milliseconds)
      timeline.advance(800.milliseconds)

      timeline.time.get.should eq(1.second)
      timeline.playing?.should be_false
      observed.should eq([400.milliseconds, 1.second])
      watch.close
    end

    it "loops and ping-pongs without accumulating boundary error" do
      looped = Garnet::Animation::Timeline.new(1.second, mode: Garnet::Animation::PlaybackMode::Loop)
      looped.play
      looped.advance(2250.milliseconds)
      looped.time.get.should eq(250.milliseconds)

      reflected = Garnet::Animation::Timeline.new(1.second, mode: Garnet::Animation::PlaybackMode::PingPong)
      reflected.play
      reflected.advance(1250.milliseconds)
      reflected.time.get.should eq(750.milliseconds)
      reflected.advance(1.second)
      reflected.time.get.should eq(250.milliseconds)
    end

    it "drives bound tracks and supports deterministic seeking" do
      timeline = Garnet::Animation::Timeline.new(2.seconds)
      value = AnimationSpec.float_track.bind(timeline.time)

      timeline.seek(1500.milliseconds)
      value.get.should eq(25.0)
      timeline.seek(500.milliseconds)
      value.get.should eq(15.0)
    end

    it "owns and advances composed automations in the same publication" do
      target = Garnet::Signals::State.new(0.0)
      tween = Garnet::Animation::Tween(Float64).new(target, 0.0, 10.0, 1.second) { |a, b, t| a + (b - a) * t }
      timeline = Garnet::Animation::Timeline.new(tween)
      observed = [] of Float64
      watch = Garnet::Signals.watch(target) { |value, _previous| observed << value }

      timeline.play
      timeline.advance(500.milliseconds)

      target.get.should eq(5.0)
      observed.should eq([5.0])
      timeline.seek(1.second)
      target.get.should eq(10.0)
      watch.close
    end

    it "rejects invalid duration and advancement" do
      expect_raises(ArgumentError) { Garnet::Animation::Timeline.new(0.seconds) }
      timeline = Garnet::Animation::Timeline.new(1.second)
      expect_raises(ArgumentError) { timeline.advance((-1).milliseconds) }
    end
  end

  describe "automation composition" do
    it "sequences automations over one explicit local timeline" do
      value = Garnet::Signals::State.new(0.0)
      first = Garnet::Animation::Tween(Float64).new(value, 0.0, 10.0, 1.second) { |a, b, t| a + (b - a) * t }
      second = Garnet::Animation::Tween(Float64).new(value, 10.0, 30.0, 2.seconds) { |a, b, t| a + (b - a) * t }
      sequence = Garnet::Animation::Sequence.new([first.as(Garnet::Animation::Automation), second.as(Garnet::Animation::Automation)])

      sequence.seek(500.milliseconds)
      value.get.should eq(5.0)
      sequence.seek(2.seconds)
      value.get.should eq(20.0)
      sequence.seek(3.seconds)
      value.get.should eq(30.0)
    end

    it "updates parallel targets in one signal batch" do
      x = Garnet::Signals::State.new(0.0)
      y = Garnet::Signals::State.new(0.0)
      combined = Garnet::Signals::Computed.new { {x.get, y.get} }
      observed = [] of Tuple(Float64, Float64)
      watch = Garnet::Signals.watch(combined) { |value, _previous| observed << value }
      horizontal = Garnet::Animation::Tween(Float64).new(x, 0.0, 10.0, 1.second) { |a, b, t| a + (b - a) * t }
      vertical = Garnet::Animation::Tween(Float64).new(y, 0.0, 20.0, 2.seconds) { |a, b, t| a + (b - a) * t }
      parallel = Garnet::Animation::Parallel.new([horizontal.as(Garnet::Animation::Automation), vertical.as(Garnet::Animation::Automation)])

      parallel.seek(500.milliseconds)

      observed.should eq([{5.0, 5.0}])
      watch.close
    end

    it "repeats an automation a finite number of times" do
      value = Garnet::Signals::State.new(0.0)
      tween = Garnet::Animation::Tween(Float64).new(value, 0.0, 10.0, 1.second) { |a, b, t| a + (b - a) * t }
      repeated = Garnet::Animation::Repeat.new(tween, 3)

      repeated.duration.should eq(3.seconds)
      repeated.seek(2500.milliseconds)
      value.get.should eq(5.0)
      repeated.seek(3.seconds)
      value.get.should eq(10.0)
    end
  end
end
