require "./spec_helper"

module Garnet::AnimationSpec
  struct Pair
    getter a : Float32, b : Float32

    def initialize(@a, @b)
    end

    def lerp(other : self, amount : Float32) : self
      Pair.new(a + (other.a - a) * amount, b + (other.b - b) * amount)
    end
  end

  describe Garnet::Animation::Ease do
    it "starts at zero and ends at one for every named curve" do
      Garnet::Animation::Ease.values.each do |ease|
        ease.apply(0.0).should be_close(0.0, 1e-9)
        ease.apply(1.0).should be_close(1.0, 1e-9)
        ease.apply(-1.0).should be_close(0.0, 1e-9)
        ease.apply(2.0).should be_close(1.0, 1e-9)
      end
    end

    it "matches reference values" do
      Garnet::Animation::Ease::Linear.apply(0.25).should eq(0.25)
      Garnet::Animation::Ease::OutCubic.apply(0.5).should eq(0.875)
      Garnet::Animation::Ease::InQuad.apply(0.5).should eq(0.25)
      Garnet::Animation::Ease::InOutCubic.apply(0.5).should eq(0.5)
      Garnet::Animation::Ease::Smoothstep.apply(0.5).should eq(0.5)
      Garnet::Animation::Ease::Step.apply(0.99).should eq(0.0)
      Garnet::Animation::Ease::OutBack.apply(0.6).should be > 1.0
    end

    it "parses symbols and provides shared easings for keyframes" do
      ease : Garnet::Animation::Ease = :in_out_sine
      ease.should eq(Garnet::Animation::Ease::InOutSine)
      ease.easing.should be(Garnet::Animation::Ease::InOutSine.easing)
      ease.easing.transform(0.5).should be_close(0.5, 1e-12)
    end
  end

  describe "Garnet::Animation.lerp" do
    it "interpolates floats, integers and custom value types" do
      Garnet::Animation.lerp(0_f32, 10_f32, 0.25).should eq(2.5_f32)
      Garnet::Animation.lerp(0.0, 10.0, 1.5).should eq(15.0)
      Garnet::Animation.lerp(0, 10, 0.26).should eq(3)
      Garnet::Animation.lerp(0_i64, 3_i64, 0.5).should be_a(Int64)
      Garnet::Animation.lerp(Pair.new(0, 0), Pair.new(2, 4), 0.5).should eq(Pair.new(1, 2))
    end

    it "provides smoothstep, remap and inverse lerp" do
      Garnet::Animation.smoothstep(0, 10, 5).should eq(0.5)
      Garnet::Animation.smoothstep(0, 10, 20).should eq(1.0)
      Garnet::Animation.smootherstep(0, 10, -1).should eq(0.0)
      Garnet::Animation.inverse_lerp(10, 20, 15).should eq(0.5)
      Garnet::Animation.inverse_lerp(3, 3, 7).should eq(0.0)
      Garnet::Animation.remap(5, 0, 10, 100, 200).should eq(150.0)
    end

    it "builds lerp tracks" do
      track = Garnet::Animation::Tracks.lerp([
        Garnet::Animation::Keyframe.new(0.seconds, 0, Garnet::Animation::Ease::Linear.easing),
        Garnet::Animation::Keyframe.new(1.second, 100),
      ])
      track.sample(500.milliseconds).should eq(50)
    end
  end

  describe Garnet::Animation::ValueTween do
    it "passes eased samples to a block and composes with sequences" do
      seen = [] of Float64
      tween = Garnet::Animation::ValueTween.new(0.0, 8.0, 1.second, Garnet::Animation::Ease::InQuad.easing) { |value| seen << value }
      seen.should eq([0.0])
      tween.advance(500.milliseconds)
      seen.last.should eq(2.0)
      tween.finished?.should be_false
      tween.advance(1.second)
      seen.last.should eq(8.0)
      tween.finished?.should be_true

      other = [] of Int32
      second = Garnet::Animation::ValueTween.new(0, 10, 1.second) { |value| other << value }
      sequence = Garnet::Animation::Sequence.new([tween.as(Garnet::Animation::Automation), second])
      sequence.seek(1500.milliseconds)
      other.last.should eq(5)
      expect_raises(ArgumentError) { Garnet::Animation::ValueTween.new(0, 1, 0.seconds) { } }
    end
  end
end
