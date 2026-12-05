require "spec"
require "../src/garnet-animation"

@[Garnet::Reflect::Type(id: "spec.falloff")]
struct SpecFalloff
  include Garnet::Reflect::Object

  @[Garnet::Reflect::Field]
  getter curve : Garnet::Animation::Curve = Garnet::Animation::Curve.new([
    Garnet::Animation::CurveKey.new(0.0, 1.0),
    Garnet::Animation::CurveKey.new(1.0, 0.0),
  ])

  def initialize(@curve : Garnet::Animation::Curve)
  end
end

describe "Garnet::Animation::Reflect" do
  it "round-trips Curve through JSON and binary codecs" do
    info = SpecFalloff.reflect_type_info
    (info.field?("curve") || raise "missing").kind.should eq(Garnet::Reflect::FieldKind::Curve)

    original = SpecFalloff.new(Garnet::Animation::Curve.new([
      Garnet::Animation::CurveKey.new(0.0, 0.0, interpolation: :linear),
      Garnet::Animation::CurveKey.new(0.5, 2.5, interpolation: :bezier, tangent_mode: :free, in_slope: 1.0, out_slope: -1.0),
      Garnet::Animation::CurveKey.new(1.0, 1.0, interpolation: :constant),
    ]))

    from_json = SpecFalloff.reflect_from_json(original.reflect_to_json)
    from_json.curve.sample(0.25).should be_close(original.curve.sample(0.25), 1e-6)
    from_json.curve.sample(0.75).should be_close(original.curve.sample(0.75), 1e-6)

    writer = Garnet::Reflect::BinaryWriter.new
    original.reflect_write_binary(writer)
    from_bin = SpecFalloff.reflect_read_binary(Garnet::Reflect::BinaryReader.new(writer.to_slice))
    from_bin.curve.keys.should eq(original.curve.keys)
  end

  it "samples PropertyTrack into a caller-provided slice without allocating" do
    track = Garnet::Animation::PropertyTrack.new("transform.position", [
      Garnet::Animation::PropertyKeyframe.new(0.0, [0.0, 10.0, -5.0], easing: "bezier", control: [0.25, 0.1, 0.25, 1.0]),
      Garnet::Animation::PropertyKeyframe.new(2.0, [10.0, 30.0, 5.0]),
    ])
    buf = StaticArray(Float64, 4).new(0.0)
    written = track.sample_into(1.0, buf.to_slice)
    written.should eq(3)
    expected = track.sample(1.0)
    3.times { |i| buf[i].should be_close(expected[i], 1e-9) }
  end
end
