require "./spec_helper"

module Garnet::AnimationSpec
  describe Garnet::Animation::Tween do
    it "holds interpolated values and counts changes" do
      tween = Garnet::Animation::Tween(Float64).new(
        0.0, 100.0, 2.seconds,
        Garnet::Animation::Linear.instance
      ) { |from, to, amount| from + (to - from) * amount }
      tween.value.should eq(0.0)
      tween.revision.should eq(0_u64)

      tween.advance(500.milliseconds)
      tween.value.should eq(25.0)
      tween.revision.should eq(1_u64)
      tween.finished?.should be_false

      tween.advance(3.seconds)
      tween.value.should eq(100.0)
      tween.finished?.should be_true
      revision = tween.revision
      tween.advance(1.second)
      tween.revision.should eq(revision)
    end

    it "can seek and reset deterministically" do
      tween = Garnet::Animation::Tween(Float64).new(10.0, 20.0, 1.second) do |from, to, amount|
        from + (to - from) * amount
      end

      tween.value.should eq(10.0)
      tween.seek(750.milliseconds)
      tween.value.should eq(17.5)
      tween.reset
      tween.value.should eq(10.0)
    end

    it "rejects invalid durations and backwards advancement" do
      expect_raises(ArgumentError) do
        Garnet::Animation::Tween(Float64).new(0.0, 1.0, 0.seconds) { |a, _b, _t| a }
      end
      tween = Garnet::Animation::Tween(Float64).new(0.0, 1.0, 1.second) { |a, b, t| a + (b - a) * t }
      expect_raises(ArgumentError) { tween.advance((-1).milliseconds) }
    end
  end
end
