require "./spec_helper"

private alias Anim = Garnet::Animation

describe Anim::Curve do
  it "samples constant, linear and Bezier segments and holds outside its keys" do
    curve = Anim::Curve.new([
      Anim::CurveKey.new(0.0, 0.0, :constant),
      Anim::CurveKey.new(1.0, 4.0, :linear),
      Anim::CurveKey.new(2.0, 8.0, tangent_mode: :flat),
      Anim::CurveKey.new(4.0, 0.0, tangent_mode: :flat),
    ])
    curve.sample(-1.0).should eq(0.0)
    curve.sample(0.99).should eq(0.0)
    curve.sample(1.5).should be_close(6.0, 1e-9)
    curve.sample(3.0).should be_close(4.0, 1e-9)
    curve.sample(2.5).should be > 6.0
    curve.sample(9.0).should eq(0.0)
    Anim::Curve.new([] of Anim::CurveKey).sample(1.0).should eq(0.0)
  end

  it "reproduces a straight line when tangents point at the neighbours" do
    curve = Anim::Curve.new([
      Anim::CurveKey.new(0.0, 0.0, tangent_mode: :linear),
      Anim::CurveKey.new(2.0, 10.0, tangent_mode: :linear),
    ])
    {0.25, 0.5, 1.0, 1.7}.each { |time| curve.sample(time).should be_close(time * 5.0, 1e-6) }
    handle = curve.out_handle(0) || fail("expected an out handle")
    handle[0].should be_close(2.0 / 3.0, 1e-12)
    handle[1].should be_close(10.0 / 3.0, 1e-12)
    curve.in_handle(0).should be_nil
    curve.out_handle(1).should be_nil
  end

  it "clamps auto tangents so the curve never overshoots its keys" do
    curve = Anim::Curve.new([
      Anim::CurveKey.new(0.0, 0.0),
      Anim::CurveKey.new(1.0, 1.0),
      Anim::CurveKey.new(1.1, 10.0),
      Anim::CurveKey.new(2.0, 10.0),
      Anim::CurveKey.new(3.0, 5.0),
    ])
    curve.in_slope(0).should eq(0.0)
    curve.out_slope(3).should eq(0.0) # a local extreme stays flat
    curve.in_slope(1).should eq(curve.out_slope(1))
    curve.out_slope(1).should be <= 3.0
    min, max = curve.value_range || fail("expected a range")
    min.should be >= 0.0
    max.should be <= 10.0 + 1e-9
  end

  it "uses stored slopes and weights for free tangents and reports Bezier overshoot" do
    curve = Anim::Curve.new([
      Anim::CurveKey.new(0.0, 0.0, tangent_mode: :free, out_slope: 30.0, out_weight: 0.5),
      Anim::CurveKey.new(1.0, 1.0, tangent_mode: :free, in_slope: 30.0, in_weight: 0.5),
    ])
    curve.out_handle(0).should eq({0.5, 15.0})
    curve.in_handle(1).should eq({0.5, -14.0})
    low, high = curve.value_range || fail("expected a range")
    high.should be > 1.0
    low.should be < 0.0
    curve.value_range(0.0, 0.0).should eq({0.0, 0.0})
  end

  it "round-trips keys through JSON and rejects invalid input" do
    keys = [
      Anim::CurveKey.new(0.0, 1.0, :linear, :flat),
      Anim::CurveKey.new(0.5, 2.0, :bezier, :free, 1.5, -2.0, 0.25, 0.75),
    ]
    curve = Anim::Curve.from_json_any(JSON.parse(Anim::Curve.new(keys).to_json_any.to_json))
    curve.keys.should eq(keys)
    Anim::CurveKey.from_json_any(JSON.parse(%({"time": 1, "value": 2}))).should eq(Anim::CurveKey.new(1.0, 2.0))
    expect_raises(ArgumentError, /strictly increasing/) { Anim::Curve.new([Anim::CurveKey.new(1.0, 0.0), Anim::CurveKey.new(1.0, 1.0)]) }
    expect_raises(ArgumentError, /weights/) { Anim::Curve.new([Anim::CurveKey.new(0.0, 0.0, out_weight: 2.0)]) }
    expect_raises(ArgumentError, /Unknown curve key interpolation/) { Anim::CurveKey.from_json_any(JSON.parse(%({"time": 0, "value": 0, "interpolation": "cubic"}))) }
    expect_raises(ArgumentError, /requires value/) { Anim::CurveKey.from_json_any(JSON.parse(%({"time": 0}))) }
  end
end
