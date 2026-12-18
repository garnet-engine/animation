module Garnet::Animation
  class AnimationGraph
    private def validate_machines
      all = @layers + @machines.values
      all.each do |layer|
        layer.states.each do |node|
          raise ArgumentError.new("State names in nested graphs cannot contain /") if !@machines.empty? && node.name.includes?('/')
          raise ArgumentError.new("History requires a machine") if node.history && !node.machine
          next unless name = node.machine
          raise ArgumentError.new("Unknown machine #{name}") unless @machines.has_key?(name)
          raise ArgumentError.new("Timed events belong on leaf states") unless node.events.empty?
        end
      end
      # Validate unused templates too, without expanding every possible instance.
      pending = @machines.transform_values { |machine| machine.states.compact_map(&.machine).to_set }
      until pending.empty?
        ready = pending.select { |_, deps| deps.empty? }.keys
        raise ArgumentError.new("Recursive machine #{pending.first_key}") if ready.empty?
        ready.each { |name| pending.delete(name) }
        pending.each_value { |deps| ready.each { |name| deps.delete(name) } }
      end
    end

    def top(path : String) : String
      @machines.empty? ? path : path.partition('/')[0]
    end

    def lineage(layer : GraphLayer, path : String) : Array(Tuple(StateNode, String, Int32))
      return [{layer.state(path), path, 0}] if @machines.empty?
      prefix = ""
      path.split('/').map_with_index do |part, index|
        node = layer.state(part)
        prefix = index.zero? ? part : "#{prefix}/#{part}"
        layer = @machines[node.machine] if node.machine
        {node, prefix, index}
      end
    end

    def leaf(layer : GraphLayer, path : String) : StateNode
      return layer.state(path) if @machines.empty?
      lineage(layer, path).last[0]
    end

    def entry(layer : GraphLayer, path : String, resume : Hash(String, String)? = nil) : String
      return path if @machines.empty?
      node = leaf(layer, path)
      while name = node.machine
        if node.history && (previous = resume.try(&.[path]?))
          return previous
        end
        machine = @machines[name]
        path += "/#{machine.initial_state}"
        node = machine.state(machine.initial_state)
      end
      path
    end

    def remember(layer : GraphLayer, path : String, resume : Hash(String, String))
      return if @machines.empty?
      lineage(layer, path).each { |node, key, _| resume[key] = path if node.history }
    end

    # Parent escape routes win. An Any State route never leaves its own machine.
    def each_route(layer : GraphLayer, path : String, &)
      prefix = ""
      parts = @machines.empty? ? {path} : path.split('/')
      parts.each_with_index do |part, depth|
        layer.route_order.each do |index|
          rule = layer.transitions[index]
          next if rule.from ? rule.from != part : rule.to == part
          yield rule, index, prefix, depth
        end
        if name = layer.state(part).machine
          layer = @machines[name]
          prefix += "#{part}/"
        end
      end
    end
  end
end
