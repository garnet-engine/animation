require "./spec_helper"

private alias A = Garnet::Animation

private def track(clip : A::PropertyClip, path : String) : A::PropertyTrack
  clip.track?(path) || fail "No track #{path}"
end

private def bob_clip : A::PropertyClip
  A::PropertyClip.new("bob", 2.0, tracks: [
    A::PropertyTrack.new("hero.position", [
      A::PropertyKeyframe.new(0.0, [0.0, 0.0], "curve"),
      A::PropertyKeyframe.new(1.0, [2.0, 4.0], "curve"),
      A::PropertyKeyframe.new(2.0, [0.0, 0.0], "linear"),
    ]),
    A::PropertyTrack.new("hero.tint", [
      A::PropertyKeyframe.new(0.0, [1.0], "ease_out"),
      A::PropertyKeyframe.new(1.0, [0.0], "linear"),
    ]),
  ], events: [A::ClipEvent.new(0.5, "step")], markers: [A::ClipMarker.new(1.0, "apex")])
end

describe "Garnet::Animation curve keys" do
  it "samples curve segments per component like Curve and round-trips tangents and markers" do
    clip = bob_clip
    track = track(clip, "hero.position")
    expected = A::Curve.new([A::CurveKey.new(0.0, 0.0), A::CurveKey.new(1.0, 2.0), A::CurveKey.new(2.0, 0.0, :linear)])
    track.sample(0.5)[0].should be_close(expected.sample(0.5), 1e-9)
    # Auto tangents are flat at the peak, so the curve eases in and out.
    track.sample(0.25)[1].should be < 1.0

    flat = A::ClipEdits.set_tangents(clip, [A::KeyRef.new("hero.position", 0.0)], :free, out_slope: 8.0)
    reparsed = A::PropertyClip.from_json(flat.to_json)
    key = track(reparsed, "hero.position").keyframes.first
    key.tangent(1).mode.should eq(A::TangentMode::Free)
    key.tangent(1).out_slope.should eq(8.0)
    reparsed.marker_time("apex").should eq(1.0)
    track(reparsed, "hero.position").sample(0.1)[1].should be > track.sample(0.1)[1]
  end

  it "shows legacy easings as matching Bezier channels and bakes them to curve keys" do
    clip = bob_clip
    tint = track(clip, "hero.tint")
    channel = tint.channel(0)
    [0.1, 0.5, 0.9].each do |time|
      channel.sample(time).should be_close(tint.sample(time)[0], 0.08)
    end
    exact = A::PropertyTrack.new("x", [A::PropertyKeyframe.new(0.0, [0.0], "bezier", [0.25, 0.1, 0.25, 1.0]),
                                       A::PropertyKeyframe.new(1.0, [10.0])])
    [0.2, 0.5, 0.8].each { |time| exact.channel(0).sample(time).should be_close(exact.sample(time)[0], 1e-6) }

    baked = A::ClipEdits.set_tangents(clip, [A::KeyRef.new("hero.tint", 0.0)], :free)
    frame = track(baked, "hero.tint").keyframes.first
    frame.easing.should eq("curve")
    [0.25, 0.5].each do |time|
      track(baked, "hero.tint").sample(time)[0].should be_close(channel.sample(time), 1e-6)
    end
  end

  it "moves, scales, removes, copies and pastes keys" do
    clip = bob_clip
    refs = [A::KeyRef.new("hero.position", 1.0)]
    moved = A::ClipEdits.move_keys(clip, refs, 0.5)
    track(moved, "hero.position").keyframes.map(&.time).should eq([0.0, 1.5, 2.0])
    landed = A::ClipEdits.move_keys(clip, refs, 1.0)
    track(landed, "hero.position").keyframes.map(&.values).should eq([[0.0, 0.0], [2.0, 4.0]])
    expect_raises(ArgumentError, /before 0/) { A::ClipEdits.move_keys(clip, refs, -2.0) }
    expect_raises(ArgumentError, /No keyframe/) { A::ClipEdits.move_keys(clip, [A::KeyRef.new("hero.tint", 0.3)], 0.1) }

    scaled = A::ClipEdits.scale_keys(clip, [A::KeyRef.new("hero.position", 1.0), A::KeyRef.new("hero.position", 2.0)], 0.5, 1.0)
    track(scaled, "hero.position").keyframes.map(&.time).should eq([0.0, 1.0, 1.5])

    removed = A::ClipEdits.remove_keys(clip, [A::KeyRef.new("hero.tint", 0.0), A::KeyRef.new("hero.tint", 1.0)])
    removed.track?("hero.tint").should be_nil

    copied = A::ClipEdits.copy_keys(clip, [A::KeyRef.new("hero.position", 1.0), A::KeyRef.new("hero.tint", 1.0)])
    pasted, keys = A::ClipEdits.paste_keys(removed, copied, 0.25)
    keys.should eq([A::KeyRef.new("hero.position", 0.25), A::KeyRef.new("hero.tint", 0.25)])
    track(pasted, "hero.tint").keyframes.map(&.values).should eq([[0.0]])
    track(pasted, "hero.position").keyframes.size.should eq(4)

    eased = A::ClipEdits.set_easing(clip, refs, "hold")
    track(eased, "hero.position").sample(1.5).should eq([2.0, 4.0])
  end

  it "keeps graph state positions and reports transition progress" do
    graph = A::AnimationGraph.from_json(<<-JSON)
      {"version":1,"parameters":[{"name":"go","kind":"bool"}],"layers":[{"name":"base","initial_state":"idle",
      "states":[{"name":"idle","motion":{"type":"clip","clip":"idle"},"position":[10,20]},{"name":"run","motion":{"type":"clip","clip":"run"}}],
      "transitions":[{"from":"idle","to":"run","duration":0.5,"conditions":[{"parameter":"go","op":"eq","value":true}]}]}]}
      JSON
    graph.layers.first.state("idle").position.should eq({10.0, 20.0})
    A::AnimationGraph.from_json(graph.to_json).layers.first.state("idle").position.should eq({10.0, 20.0})
    evaluator = A::GraphEvaluator.new(graph)
    evaluator.transition_progress("base").should be_nil
    evaluator.set_bool("go", true)
    evaluator.advance(0.01.seconds)
    evaluator.current_state("base").should eq("run")
    evaluator.outgoing_state("base").should eq("idle")
    evaluator.advance(0.25.seconds)
    (evaluator.transition_progress("base") || fail "no transition").should be_close(0.5, 1e-6)
  end
end
