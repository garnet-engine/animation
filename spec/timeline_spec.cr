require "./spec_helper"

module Garnet::AnimationSpec
  def self.lerp_tween(from : Float64, to : Float64, duration : Time::Span) : Garnet::Animation::Tween(Float64)
    Garnet::Animation::Tween(Float64).new(from, to, duration) { |a, b, t| a + (b - a) * t }
  end

  describe Garnet::Animation::Timeline do
    it "publishes explicit time and stops at the end in once mode" do
      timeline = Garnet::Animation::Timeline.new(1.second)
      timeline.revision.should eq(0_u64)

      timeline.play
      timeline.advance(400.milliseconds)
      timeline.time.should eq(400.milliseconds)
      timeline.revision.should eq(1_u64)
      timeline.advance(800.milliseconds)

      timeline.time.should eq(1.second)
      timeline.revision.should eq(2_u64)
      timeline.playing?.should be_false
    end

    it "keeps its revision when time does not change" do
      timeline = Garnet::Animation::Timeline.new(1.second)
      timeline.seek(Time::Span.zero)
      timeline.revision.should eq(0_u64)
      timeline.advance(100.milliseconds) # paused
      timeline.revision.should eq(0_u64)
      timeline.seek(250.milliseconds)
      timeline.seek(250.milliseconds)
      timeline.revision.should eq(1_u64)
    end

    it "loops and ping-pongs without accumulating boundary error" do
      looped = Garnet::Animation::Timeline.new(1.second, mode: Garnet::Animation::PlaybackMode::Loop)
      looped.play
      looped.advance(2250.milliseconds)
      looped.time.should eq(250.milliseconds)

      reflected = Garnet::Animation::Timeline.new(1.second, mode: Garnet::Animation::PlaybackMode::PingPong)
      reflected.play
      reflected.advance(1250.milliseconds)
      reflected.time.should eq(750.milliseconds)
      reflected.advance(1.second)
      reflected.time.should eq(250.milliseconds)
    end

    it "drives bound tracks and supports deterministic seeking" do
      timeline = Garnet::Animation::Timeline.new(2.seconds)
      value = AnimationSpec.float_track.bind(timeline)

      timeline.seek(1500.milliseconds)
      value.value.should eq(25.0)
      timeline.seek(500.milliseconds)
      value.value.should eq(15.0)
    end

    it "owns and advances composed automations in the same publication" do
      tween = AnimationSpec.lerp_tween(0.0, 10.0, 1.second)
      timeline = Garnet::Animation::Timeline.new(tween)

      timeline.play
      timeline.advance(500.milliseconds)

      tween.value.should eq(5.0)
      tween.revision.should eq(1_u64)
      timeline.seek(1.second)
      tween.value.should eq(10.0)
    end

    it "rejects invalid duration and advancement" do
      expect_raises(ArgumentError) { Garnet::Animation::Timeline.new(0.seconds) }
      timeline = Garnet::Animation::Timeline.new(1.second)
      expect_raises(ArgumentError) { timeline.advance((-1).milliseconds) }
    end
  end

  describe "automation composition" do
    it "sequences automations over one explicit local timeline" do
      first = AnimationSpec.lerp_tween(0.0, 10.0, 1.second)
      second = AnimationSpec.lerp_tween(10.0, 30.0, 2.seconds)
      sequence = Garnet::Animation::Sequence.new([first.as(Garnet::Animation::Automation), second.as(Garnet::Animation::Automation)])

      sequence.seek(500.milliseconds)
      first.value.should eq(5.0)
      second.value.should eq(10.0)
      sequence.seek(2.seconds)
      first.value.should eq(10.0)
      second.value.should eq(20.0)
      sequence.seek(3.seconds)
      second.value.should eq(30.0)
      sequence.seek(Time::Span.zero)
      first.value.should eq(0.0)
      second.value.should eq(10.0)
    end

    it "updates parallel targets in one seek" do
      horizontal = AnimationSpec.lerp_tween(0.0, 10.0, 1.second)
      vertical = AnimationSpec.lerp_tween(0.0, 20.0, 2.seconds)
      parallel = Garnet::Animation::Parallel.new([horizontal.as(Garnet::Animation::Automation), vertical.as(Garnet::Animation::Automation)])

      parallel.seek(500.milliseconds)

      {horizontal.value, vertical.value}.should eq({5.0, 5.0})
      {horizontal.revision, vertical.revision}.should eq({1_u64, 1_u64})
    end

    it "repeats an automation a finite number of times" do
      tween = AnimationSpec.lerp_tween(0.0, 10.0, 1.second)
      repeated = Garnet::Animation::Repeat.new(tween, 3)

      repeated.duration.should eq(3.seconds)
      repeated.seek(2500.milliseconds)
      tween.value.should eq(5.0)
      repeated.seek(3.seconds)
      tween.value.should eq(10.0)
    end
  end
end
