require "./spec_helper"

module Garnet::AnimationSpec
  describe Garnet::Animation::Tween do
    it "writes interpolated values into a state" do
      target = Garnet::Signals::State.new(0.0)
      tween = Garnet::Animation::Tween(Float64).new(
        target, 0.0, 100.0, 2.seconds,
        Garnet::Animation::Linear.instance
      ) { |from, to, amount| from + (to - from) * amount }

      tween.advance(500.milliseconds)
      target.get.should eq(25.0)
      tween.finished?.should be_false

      tween.advance(3.seconds)
      target.get.should eq(100.0)
      tween.finished?.should be_true
    end

    it "can seek and reset deterministically" do
      target = Garnet::Signals::State.new(7.0)
      tween = Garnet::Animation::Tween(Float64).new(target, 10.0, 20.0, 1.second) do |from, to, amount|
        from + (to - from) * amount
      end

      target.get.should eq(10.0)
      tween.seek(750.milliseconds)
      target.get.should eq(17.5)
      tween.reset
      target.get.should eq(10.0)
    end

    it "rejects invalid durations and backwards advancement" do
      target = Garnet::Signals::State.new(0.0)
      expect_raises(ArgumentError) do
        Garnet::Animation::Tween(Float64).new(target, 0.0, 1.0, 0.seconds) { |a, _b, _t| a }
      end
      tween = Garnet::Animation::Tween(Float64).new(target, 0.0, 1.0, 1.second) { |a, b, t| a + (b - a) * t }
      expect_raises(ArgumentError) { tween.advance((-1).milliseconds) }
    end
  end
end
