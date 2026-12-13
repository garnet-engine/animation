require "spec"
require "../src/garnet-animation"

describe Garnet::Animation::PropertyClip do
  it "samples scalar/vector tracks with easings, fires crossed events, and round-trips JSON" do
    clip = Garnet::Animation::PropertyClip.new(
      "door_open",
      1.0,
      looping: false,
      tracks: [
        Garnet::Animation::PropertyTrack.new("door.transform.y", [
          Garnet::Animation::PropertyKeyframe.new(0.0, [0.0], "linear"),
          Garnet::Animation::PropertyKeyframe.new(1.0, [4.0], "linear"),
        ]),
        Garnet::Animation::PropertyTrack.new("door.tint", [
          Garnet::Animation::PropertyKeyframe.new(0.0, [1.0, 0.0, 0.0], "hold"),
          Garnet::Animation::PropertyKeyframe.new(0.5, [0.0, 1.0, 0.0], "linear"),
        ]),
      ],
      events: [
        Garnet::Animation::ClipEvent.new(0.25, "latch"),
        Garnet::Animation::ClipEvent.new(0.9, "opened", "heavy"),
      ],
    )

    reparsed = Garnet::Animation::PropertyClip.from_json(clip.to_json)
    reparsed.sample(0.25)["door.transform.y"].first.should be_close(1.0, 1e-6)
    reparsed.sample(0.25)["door.tint"].should eq([1.0, 0.0, 0.0])
    reparsed.sample(0.5)["door.tint"].should eq([0.0, 1.0, 0.0])
    reparsed.crossed_events(0.0, 0.5).map(&.name).should eq(["latch"])
    reparsed.crossed_events(0.5, 1.0).map { |event| {event.name, event.payload} }.should eq([{"opened", "heavy"}])
  end
end

describe Garnet::Animation::AnimationGraph do
  it "evaluates 1D and 2D blend spaces, state transitions, trigger consumption, bone masks, and events" do
    locomotion = Garnet::Animation::BlendSpace1D.new("speed", [
      Garnet::Animation::BlendSample1D.new("idle", 0.0),
      Garnet::Animation::BlendSample1D.new("walk", 2.0),
      Garnet::Animation::BlendSample1D.new("run", 6.0),
    ])
    strafe = Garnet::Animation::BlendSpace2D.new("move_x", "move_y", [
      Garnet::Animation::BlendSample2D.new("fwd", 0.0, 1.0),
      Garnet::Animation::BlendSample2D.new("back", 0.0, -1.0),
      Garnet::Animation::BlendSample2D.new("left", -1.0, 0.0),
      Garnet::Animation::BlendSample2D.new("right", 1.0, 0.0),
    ])

    base_layer = Garnet::Animation::GraphLayer.new(
      "base",
      "locomotion",
      [
        Garnet::Animation::StateNode.new("locomotion", Garnet::Animation::StateMotion.blend_1d(locomotion),
          [Garnet::Animation::ClipEvent.new(0.5, "footstep", "left")]),
        Garnet::Animation::StateNode.new("jump", Garnet::Animation::StateMotion.clip("jump", looping: false)),
        Garnet::Animation::StateNode.new("strafe", Garnet::Animation::StateMotion.blend_2d(strafe)),
      ],
      [
        Garnet::Animation::Transition.new("locomotion", "jump", duration: 0.1,
          conditions: [Garnet::Animation::Condition.new("jump", Garnet::Animation::ConditionOp::Trigger)]),
        Garnet::Animation::Transition.new("jump", "locomotion", duration: 0.1, has_exit_time: true, exit_time: 0.8),
        Garnet::Animation::Transition.new("locomotion", "strafe", duration: 0.0,
          conditions: [Garnet::Animation::Condition.new("aiming", Garnet::Animation::ConditionOp::Eq, bool_value: true)]),
      ],
    )

    upper_layer = Garnet::Animation::GraphLayer.new(
      "upper",
      "relaxed",
      [
        Garnet::Animation::StateNode.new("relaxed", Garnet::Animation::StateMotion.clip("idle")),
        Garnet::Animation::StateNode.new("wave", Garnet::Animation::StateMotion.clip("wave")),
      ],
      [
        Garnet::Animation::Transition.new("relaxed", "wave", duration: 0.2,
          conditions: [Garnet::Animation::Condition.new("wave", Garnet::Animation::ConditionOp::Trigger)]),
      ],
      weight: 0.8_f32,
      mask: Garnet::Animation::BoneMask.new("upper_body", {"spine" => 0.5_f32, "arm_r" => 1.0_f32}),
    )

    graph = Garnet::Animation::AnimationGraph.new(
      [
        Garnet::Animation::ParameterDef.new("speed", Garnet::Animation::ParameterKind::Float, default_float: 0.0),
        Garnet::Animation::ParameterDef.new("move_x", Garnet::Animation::ParameterKind::Float, default_float: 0.0),
        Garnet::Animation::ParameterDef.new("move_y", Garnet::Animation::ParameterKind::Float, default_float: 1.0),
        Garnet::Animation::ParameterDef.new("aiming", Garnet::Animation::ParameterKind::Bool, default_bool: false),
        Garnet::Animation::ParameterDef.new("jump", Garnet::Animation::ParameterKind::Trigger),
        Garnet::Animation::ParameterDef.new("wave", Garnet::Animation::ParameterKind::Trigger),
      ],
      [base_layer, upper_layer],
    )

    reparsed = Garnet::Animation::AnimationGraph.from_json(graph.to_json)
    eval = Garnet::Animation::GraphEvaluator.new(reparsed, {"idle" => 1.0, "walk" => 1.0, "run" => 0.8, "jump" => 0.5, "wave" => 1.0})

    # 1D blend midpoint between walk (2.0) and run (6.0) at speed 4.0 -> 50/50.
    eval.set_float("speed", 4.0)
    layer0 = eval.evaluate.first
    layer0.to_samples.map { |sample| {sample.clip, sample.weight.round(2)} }.should eq([{"walk", 0.5_f32}, {"run", 0.5_f32}])

    # Stepping across 0.5s fires the footstep event once.
    events = eval.advance(0.6.seconds)
    events.map { |event| {event.name, event.payload} }.should eq([{"footstep", "left"}])

    # Trigger transitions into jump with crossfade and consumes the trigger.
    eval.fire_trigger("jump")
    eval.advance(0.01.seconds)
    eval.current_state("base").should eq("jump")
    eval.parameters.triggered?("jump").should be_false
    eval.transitioning?("base").should be_true

    # Advance through exit time (0.8 * 0.5s = 0.4s) -> returns to locomotion.
    eval.advance(0.45.seconds)
    eval.current_state("base").should eq("locomotion")

    # 2D blend space in strafe state + upper-body masked layer.
    eval.set_bool("aiming", true)
    eval.set_float("move_x", 0.5)
    eval.set_float("move_y", 0.5)
    eval.fire_trigger("wave")
    eval.advance(0.05.seconds)
    eval.current_state("base").should eq("strafe")
    eval.current_state("upper").should eq("wave")
    evals = eval.evaluate
    evals[0].to_samples.sum(&.weight).should be_close(1.0_f32, 0.01_f32)
    mask = evals[1].mask.should_not be_nil
    mask.weights["arm_r"].should eq(1.0_f32)
  end

  it "round-trips and evaluates false boolean conditions" do
    cond = Garnet::Animation::Condition.new("wind_gust", Garnet::Animation::ConditionOp::Eq, bool_value: false)
    reparsed = Garnet::Animation::Condition.from_json_any(cond.to_json_any)
    reparsed.bool_value.should be_false

    params = Garnet::Animation::ParameterSet.new([
      Garnet::Animation::ParameterDef.new("wind_gust", Garnet::Animation::ParameterKind::Bool, default_bool: true),
    ])
    reparsed.satisfied?(params).should be_false
    params.set_bool("wind_gust", false)
    reparsed.satisfied?(params).should be_true
  end
end
