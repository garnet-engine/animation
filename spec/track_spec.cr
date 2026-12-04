require "./spec_helper"

module Garnet::AnimationSpec
  def self.float_track(easing = Garnet::Animation::Linear.instance)
    Garnet::Animation::Track(Float64).new([
      Garnet::Animation::Keyframe.new(0.seconds, 10.0, easing),
      Garnet::Animation::Keyframe.new(2.seconds, 30.0),
    ]) { |from, to, amount| from + (to - from) * amount }
  end

  describe Garnet::Animation::Track do
    it "provides typed scalar interpolation constructors" do
      float32 = Garnet::Animation::Tracks.float32([
        Garnet::Animation::Keyframe.new(0.seconds, 0_f32),
        Garnet::Animation::Keyframe.new(1.second, 8_f32),
      ])
      float64 = Garnet::Animation::Tracks.float64([
        Garnet::Animation::Keyframe.new(0.seconds, 2.0),
        Garnet::Animation::Keyframe.new(1.second, 4.0),
      ])

      float32.sample(250.milliseconds).should eq(2_f32)
      float64.sample(500.milliseconds).should eq(3.0)
    end

    it "clamps and linearly interpolates explicit time samples" do
      track = AnimationSpec.float_track
      track.sample((-1).seconds).should eq(10.0)
      track.sample(1.second).should eq(20.0)
      track.sample(3.seconds).should eq(30.0)
    end

    it "supports hold keyframes" do
      track = Garnet::Animation::Track(Float64).new([
        Garnet::Animation::Keyframe.new(0.seconds, 10.0, Garnet::Animation::Hold.instance),
        Garnet::Animation::Keyframe.new(2.seconds, 30.0),
      ]) { |from, to, amount| from + (to - from) * amount }

      track.sample(1.999.seconds).should eq(10.0)
      track.sample(2.seconds).should eq(30.0)
    end

    it "binds sampling to a timeline and resamples on revision change" do
      timeline = Garnet::Animation::Timeline.new(2.seconds)
      value = AnimationSpec.float_track.bind(timeline)
      value.value.should eq(10.0)
      value.revision.should eq(0_u64)

      timeline.seek(500.milliseconds)
      value.value.should eq(15.0)
      value.revision.should eq(1_u64)

      timeline.seek(3.seconds) # clamps to 2s, the last keyframe
      timeline.seek(2.seconds)
      value.value.should eq(30.0)
      value.revision.should eq(2_u64)
    end

    it "rejects empty and unordered keyframes" do
      expect_raises(ArgumentError, "at least one") do
        Garnet::Animation::Track(Float64).new([] of Garnet::Animation::Keyframe(Float64)) { |a, _b, _t| a }
      end
      expect_raises(ArgumentError, "strictly increasing") do
        Garnet::Animation::Track(Float64).new([
          Garnet::Animation::Keyframe.new(1.second, 1.0),
          Garnet::Animation::Keyframe.new(1.second, 2.0),
        ]) { |a, _b, _t| a }
      end
    end
  end

  describe Garnet::Animation::CubicBezier do
    it "maps endpoints exactly and produces a bounded timing curve" do
      easing = Garnet::Animation::CubicBezier.new(0.42, 0.0, 0.58, 1.0)
      easing.transform(0.0).should eq(0.0)
      easing.transform(1.0).should eq(1.0)
      easing.transform(0.5).should be_close(0.5, 0.000001)
    end

    it "rejects control points that cannot represent time" do
      expect_raises(ArgumentError) { Garnet::Animation::CubicBezier.new(-0.1, 0.0, 0.5, 1.0) }
      expect_raises(ArgumentError) { Garnet::Animation::CubicBezier.new(0.5, 0.0, 1.1, 1.0) }
    end
  end
end
