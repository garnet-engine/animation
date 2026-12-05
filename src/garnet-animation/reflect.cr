require "garnet-reflect"
require "./curve"

module Garnet::Reflect
  module Codec
    def self.kind(type : Garnet::Animation::Curve.class) : FieldKind
      FieldKind::Curve
    end

    def self.write_binary(writer : BinaryWriter, value : Garnet::Animation::Curve, quant : Quantization? = nil) : Nil
      writer.write_varuint(value.keys.size.to_u64)
      value.keys.each do |key|
        writer.write_f64(key.time)
        writer.write_f64(key.value)
        writer.write_u8(key.interpolation.value.to_u8)
        writer.write_u8(key.tangent_mode.value.to_u8)
        writer.write_f64(key.in_slope)
        writer.write_f64(key.out_slope)
        writer.write_f64(key.in_weight)
        writer.write_f64(key.out_weight)
      end
    end

    def self.read_binary(reader : BinaryReader, type : Garnet::Animation::Curve.class, quant : Quantization? = nil) : Garnet::Animation::Curve
      count = reader.read_varuint.to_i32
      keys = Array(Garnet::Animation::CurveKey).new(count) do
        time = reader.read_f64
        val = reader.read_f64
        interp = Garnet::Animation::CurveInterpolation.from_value(reader.read_u8.to_i32)
        mode = Garnet::Animation::TangentMode.from_value(reader.read_u8.to_i32)
        in_slope = reader.read_f64
        out_slope = reader.read_f64
        in_weight = reader.read_f64
        out_weight = reader.read_f64
        Garnet::Animation::CurveKey.new(time, val, interp, mode, in_slope, out_slope, in_weight, out_weight)
      end
      Garnet::Animation::Curve.new(keys)
    end

    def self.write_json(builder : JSON::Builder, value : Garnet::Animation::Curve) : Nil
      builder.object do
        builder.field("keys") do
          builder.array do
            value.keys.each do |key|
              builder.object do
                builder.field("time", key.time)
                builder.field("value", key.value)
                builder.field("interpolation", key.interpolation.to_s.underscore)
                builder.field("tangent_mode", key.tangent_mode.to_s.underscore)
                builder.field("in_slope", key.in_slope)
                builder.field("out_slope", key.out_slope)
                builder.field("in_weight", key.in_weight)
                builder.field("out_weight", key.out_weight)
              end
            end
          end
        end
      end
    end

    def self.read_json(parser : JSON::PullParser, type : Garnet::Animation::Curve.class) : Garnet::Animation::Curve
      keys = [] of Garnet::Animation::CurveKey
      if parser.kind.begin_array?
        parser.read_array { keys << read_curve_key(parser) }
      else
        parser.read_object do |field|
          if field == "keys"
            parser.read_array { keys << read_curve_key(parser) }
          else
            parser.skip
          end
        end
      end
      Garnet::Animation::Curve.new(keys)
    end

    private def self.read_curve_key(parser : JSON::PullParser) : Garnet::Animation::CurveKey
      time = 0.0
      val = 0.0
      has_time = false
      has_val = false
      interp = Garnet::Animation::CurveInterpolation::Bezier
      mode = Garnet::Animation::TangentMode::Auto
      in_slope = 0.0
      out_slope = 0.0
      in_weight = 1.0 / 3.0
      out_weight = 1.0 / 3.0
      parser.read_object do |key|
        case key
        when "time"
          time = read_json(parser, Float64)
          has_time = true
        when "value"
          val = read_json(parser, Float64)
          has_val = true
        when "interpolation"
          interp = read_json(parser, Garnet::Animation::CurveInterpolation)
        when "tangent_mode"
          mode = read_json(parser, Garnet::Animation::TangentMode)
        when "in_slope"
          in_slope = read_json(parser, Float64)
        when "out_slope"
          out_slope = read_json(parser, Float64)
        when "in_weight"
          in_weight = read_json(parser, Float64)
        when "out_weight"
          out_weight = read_json(parser, Float64)
        else
          parser.skip
        end
      end
      raise Error.new("CurveKey requires time and value", code: "missing_field") unless has_time && has_val
      Garnet::Animation::CurveKey.new(time, val, interp, mode, in_slope, out_slope, in_weight, out_weight)
    end
  end
end
