module Garnet::Animation
  record BlendAxis, minimum : Float64, maximum : Float64, step : Float64, unit : String = "" do
    include JSON::Serializable

    def validate
      raise ArgumentError.new("Invalid blend axis") unless minimum.finite? && maximum.finite? && maximum > minimum && step.finite? && step > 0
    end
  end

  # Bowyer-Watson triangulation in parameter space. The same triangles drive
  # the editor overlay and playback. Outside the hull, project to its edge.
  class BlendMesh
    alias Point = Tuple(Float64, Float64)
    alias Triangle = Tuple(Int32, Int32, Int32)
    getter triangles = [] of Triangle
    @points : Array(Point)
    @edges = [] of Tuple(Int32, Int32)

    def initialize(samples : Array(BlendSample2D))
      @points = samples.map { |sample| {sample.x, sample.y} }
      raise ArgumentError.new("Duplicate blend position") unless @points.uniq.size == samples.size
      triangulate if samples.size >= 3
      if @triangles.empty?
        @points.each_index.to_a.sort_by { |i| @points[i] }.each_cons_pair { |a, b| @edges << {a, b} }
      else
        @edges = boundary(@triangles)
      end
    end

    private def cross(a, b, c)
      (b[0] - a[0]) * (c[1] - a[1]) - (b[1] - a[1]) * (c[0] - a[0])
    end

    private def boundary(triangles)
      edges = Set(Tuple(Int32, Int32)).new
      triangles.each do |first, second, third|
        { {first, second}, {second, third}, {third, first} }.each do |pair|
          edge = pair.minmax
          edges.delete(edge) unless edges.add?(edge)
        end
      end
      edges.to_a
    end

    private def inside_circle?(triangle, p)
      a, b, c = triangle.map { |i| {@points[i][0] - p[0], @points[i][1] - p[1]} }
      origin = {0.0, 0.0}
      (a[0]**2 + a[1]**2) * cross(origin, b, c) +
        (b[0]**2 + b[1]**2) * cross(origin, c, a) +
        (c[0]**2 + c[1]**2) * cross(origin, a, b) >= 0
    end

    private def triangulate
      n = @points.size
      x, y = @points.first
      span = @points.max_of { |point_x, point_y| {(point_x - x).abs, (point_y - y).abs}.max } * 64.0
      @points.concat([{x - span, y - span}, {x + span, y - span}, {x, y + span}])
      @triangles << {n, n + 1, n + 2}
      n.times do |i|
        removed, @triangles = @triangles.partition { |face| inside_circle?(face, @points[i]) }
        boundary(removed).each do |a, b|
          area = cross(@points[a], @points[b], @points[i])
          next if area.zero?
          @triangles << (area > 0 ? {a, b, i} : {b, a, i})
        end
      end
      @triangles.reject! { |face| face.max >= n }
      @points.pop(3)
    end

    def weights(p : Point) : Array(Tuple(Int32, Float64))
      return [{0, 1.0}] if @points.size == 1
      @triangles.each do |i, j, k|
        a, b, c = @points[i], @points[j], @points[k]
        area = cross(a, b, c)
        u = cross(b, c, p) / area
        v = cross(c, a, p) / area
        w = 1.0 - u - v
        next if {u, v, w}.min < -1e-9
        return [{i, u}, {j, v}, {k, w}]
      end
      nearest(p)
    end

    private def nearest(p)
      best = Float64::INFINITY
      result = [] of Tuple(Int32, Float64)
      @edges.each do |i, j|
        a, b = @points[i], @points[j]
        dx, dy = b[0] - a[0], b[1] - a[1]
        t = (((p[0] - a[0])*dx + (p[1] - a[1])*dy)/(dx*dx + dy*dy)).clamp(0.0, 1.0)
        d = (p[0] - a[0] - t*dx)**2 + (p[1] - a[1] - t*dy)**2
        next unless d < best
        best = d
        result = [{i, 1.0 - t}, {j, t}]
      end
      result
    end
  end
end
