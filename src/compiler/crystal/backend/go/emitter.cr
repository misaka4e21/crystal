module Crystal
  class GoBackend < Backend
    class Emitter
      def initialize(@backend : GoBackend, @type_mapper : TypeMapper)
        reset
      end

      def reset : Nil
        @type_defs = [] of String
        @method_defs = [] of String
        @top_level_lines = [] of String
        @needs_fmt = false
      end

      def type_defs : Array(String)
        @type_defs.not_nil!
      end

      def method_defs : Array(String)
        @method_defs.not_nil!
      end

      def top_level_lines : Array(String)
        @top_level_lines.not_nil!
      end

      def needs_fmt? : Bool
        @needs_fmt || false
      end

      def emit_program(node : ASTNode) : Nil
        case node
        when Expressions then node.expressions.each { |expr| emit_program(expr) }
        when Require, Nop
        when ClassDef then emit_class_def(node)
        when Def then method_defs << emit_top_level_def(node)
        when ModuleDef then emit_program(node.body)
        else
          top_level_lines << emit_node(node, indent: "  ")
        end
      end

      private def emit_node(node : ASTNode, indent : String = "") : String
        case node
        when Expressions then node.expressions.map { |expr| emit_node(expr, indent) }.reject(&.empty?).join("\n")
        when Require, Nop then ""
        when StringLiteral then @needs_fmt = true; "#{indent}fmt.Println(#{node.value.inspect})"
        when NumberLiteral then @needs_fmt = true; "#{indent}fmt.Println(#{node.value})"
        when BoolLiteral then @needs_fmt = true; "#{indent}fmt.Println(#{node.value})"
        when NilLiteral then "#{indent}runtime.IgnoreNil()"
        when Call then emit_call(node, indent)
        when If then emit_if(node, indent)
        when While then emit_while(node, indent)
        when Return then "#{indent}return #{emit_expr(node.exp.not_nil!)}"
        when And then "#{indent}if #{emit_expr(node.left)} && #{emit_expr(node.right)} { panic(\"unsupported standalone and\") }"
        when Or then "#{indent}if #{emit_expr(node.left)} || #{emit_expr(node.right)} { panic(\"unsupported standalone or\") }"
        when Assign then emit_assign(node, indent)
        when Def then emit_def(node)
        when ClassDef then emit_class_def(node); ""
        when ReadInstanceVar then "#{indent}#{emit_expr(node.obj.not_nil!)}.#{@backend.go_ident(node.name)}"
        else
          raise CompilerError.new("Go backend does not yet support #{node.class_desc}")
        end
      end

      private def emit_call(node : Call, indent : String) : String
        if node.obj.nil? && node.name == "puts"
          @needs_fmt = true
          args = node.args.map { |arg| emit_expr(arg) }.join(", ")
          "#{indent}fmt.Println(#{args})"
        elsif node.obj.nil? && node.name == "print"
          @needs_fmt = true
          args = node.args.map { |arg| emit_expr(arg) }.join(", ")
          "#{indent}fmt.Print(#{args})"
        elsif node.obj.nil? && node.name == "spawn"
          block = node.block || raise CompilerError.new("spawn without block is not supported yet")
          "#{indent}go func() {\n#{emit_node(block.body, indent + "  ")}\n#{indent}}()"
        elsif node.obj.nil? && infix_call?(node.name)
          lhs = node.args[0]?
          rhs = node.args[1]?
          unless lhs && rhs
            raise CompilerError.new("Go backend expected two operands for #{node.name}")
          end
          "#{indent}#{emit_expr(lhs)} #{node.name} #{emit_expr(rhs)}"
        elsif node.obj && infix_call?(node.name)
          rhs = node.args[0]? || raise CompilerError.new("Go backend expected one rhs operand for #{node.name}")
          "#{indent}#{emit_expr(node.obj.not_nil!)} #{node.name} #{emit_expr(rhs)}"
        elsif node.obj.nil?
          args = node.args.map { |arg| emit_expr(arg) }.join(", ")
          "#{indent}#{@backend.go_ident(node.name)}(#{args})"
        elsif channel_type_reference?(node.obj.not_nil!) || channel_instance?(node.obj.not_nil!)
          "#{indent}#{emit_channel_call(node)}"
        elsif mutex_type_reference?(node.obj.not_nil!) || mutex_instance?(node.obj.not_nil!)
          "#{indent}#{emit_mutex_call(node)}"
        elsif condition_variable_type_reference?(node.obj.not_nil!) || condition_variable_instance?(node.obj.not_nil!)
          "#{indent}#{emit_condition_variable_call(node)}"
        elsif node.name == "allocate"
          type_name = emit_type_name(node.obj.not_nil!)
          raise CompilerError.new("Go backend only supports zero-arg allocate for now") unless node.args.empty?
          "#{indent}&#{type_name}{}"
        elsif node.name == "new" && channel_type_reference?(node.obj.not_nil!)
          elem_type = @backend.channel_element_type(node.obj.not_nil!)
          "#{indent}runtime.NewChannel[#{elem_type}]()"
        elsif node.name == "new" && mutex_type_reference?(node.obj.not_nil!)
          "#{indent}runtime.NewMutex()"
        elsif node.name == "new" && condition_variable_type_reference?(node.obj.not_nil!)
          lock = node.args[0]? || raise CompilerError.new("ConditionVariable.new expects a lock")
          "#{indent}runtime.NewConditionVariable(#{emit_expr(lock)})"
        elsif node.name == "new"
          type_name = emit_type_name(node.obj.not_nil!)
          if node.args.empty?
            "#{indent}&#{type_name}{}"
          else
            args = node.args.map { |arg| emit_expr(arg) }.join(", ")
            "#{indent}func() *#{type_name} { tmp := &#{type_name}{}; tmp.initialize(#{args}); return tmp }()"
          end
        else
          raise CompilerError.new("Go backend does not yet support receiver calls: #{node.name}")
        end
      end

      private def emit_if(node : If, indent : String) : String
        <<-GO
          #{indent}if #{emit_expr(node.cond)} {
          #{emit_node(node.then, indent + "  ")}
          #{indent}} else {
          #{emit_node(node.else, indent + "  ")}
          #{indent}}
        GO
      end

      private def emit_while(node : While, indent : String) : String
        <<-GO
          #{indent}for #{emit_expr(node.cond)} {
          #{emit_node(node.body, indent + "  ")}
          #{indent}}
        GO
      end

      private def emit_assign(node : Assign, indent : String) : String
        target, op = case node.target
                     when Var then {@backend.go_ident(node.target.as(Var).name), ":="}
                     when InstanceVar then {"self.#{@backend.go_ident(node.target.as(InstanceVar).name.lchop("@"))}", "="}
                     else raise CompilerError.new("Go backend only supports simple local assignments for now")
                     end
        "#{indent}#{target} #{op} #{emit_expr(node.value)}"
      end

      private def emit_def(node : Def) : String
        raise CompilerError.new("Go backend does not yet support instance methods") unless node.receiver.nil?
        args = node.args.map { |arg| "#{@backend.go_ident(arg.name)} #{@backend.go_type_for_arg(arg)}" }.join(", ")
        return_type = @backend.def_return_type(node)
        body = emit_function_body(node.body, returns_value: !return_type.nil?)
        if return_type
          <<-GO
            func #{@backend.go_ident(node.name)}(#{args}) #{return_type} {
            #{body}
            }
          GO
        else
          <<-GO
            func #{@backend.go_ident(node.name)}(#{args}) {
            #{body}
            }
          GO
        end
      end

      private def emit_function_body(node : ASTNode, returns_value : Bool = true) : String
        case node
        when Expressions
          expressions = node.expressions.reject(&.is_a?(Nop))
          return returns_value ? "  return #{@backend.zero_value_for(node.type?)}" : "" if expressions.empty?
          statements = expressions[0...-1].map { |expr| emit_node(expr, indent: "  ") }
          tail = expressions.last
          tail_line = if returns_value
                        case tail
                        when Return then emit_node(tail, indent: "  ")
                        when Assign then "#{emit_node(tail, indent: "  ")}\n  return #{@backend.zero_value_for(node.type?)}"
                        else "  return #{emit_expr(tail)}"
                        end
                      else
                        emit_node(tail, indent: "  ")
                      end
          (statements + [tail_line]).join("\n")
        when Return
          emit_node(node, indent: "  ")
        else
          returns_value ? "  return #{emit_expr(node)}" : emit_node(node, indent: "  ")
        end
      end

      private def emit_expr(node : ASTNode) : String
        case node
        when StringLiteral then node.value.inspect
        when NumberLiteral then node.value
        when BoolLiteral then node.value.to_s
        when Var then @backend.go_ident(node.name)
        when InstanceVar then "self.#{@backend.go_ident(node.name.lchop("@"))}"
        when Call then emit_call_expr(node)
        when ReadInstanceVar then "#{emit_expr(node.obj.not_nil!)}.#{@backend.go_ident(node.name)}"
        when Path then emit_type_name(node)
        when NilLiteral then "nil"
        else
          raise CompilerError.new("Go backend cannot yet express #{node.class_desc} as an expression")
        end
      end

      private def emit_call_expr(node : Call) : String
        if node.obj.nil? && node.name == "puts"
          "runtime.SprintfLine(#{node.args.map { |arg| emit_expr(arg) }.join(", ")})"
        elsif node.obj.nil? && infix_call?(node.name)
          lhs = node.args[0]?
          rhs = node.args[1]?
          unless lhs && rhs
            raise CompilerError.new("Go backend expected two operands for #{node.name}")
          end
          "(#{emit_expr(lhs)} #{node.name} #{emit_expr(rhs)})"
        elsif node.obj && infix_call?(node.name)
          rhs = node.args[0]? || raise CompilerError.new("Go backend expected one rhs operand for #{node.name}")
          "(#{emit_expr(node.obj.not_nil!)} #{node.name} #{emit_expr(rhs)})"
        elsif node.obj && node.name == "allocate"
          type_name = emit_type_name(node.obj.not_nil!)
          "&#{type_name}{}"
        elsif node.obj && node.name == "new" && channel_type_reference?(node.obj.not_nil!)
          elem_type = @backend.channel_element_type(node.obj.not_nil!)
          "runtime.NewChannel[#{elem_type}]()"
        elsif node.obj && node.name == "new" && mutex_type_reference?(node.obj.not_nil!)
          "runtime.NewMutex()"
        elsif node.obj && node.name == "new" && condition_variable_type_reference?(node.obj.not_nil!)
          lock = node.args[0]? || raise CompilerError.new("ConditionVariable.new expects a lock")
          "runtime.NewConditionVariable(#{emit_expr(lock)})"
        elsif node.obj && node.name == "new"
          type_name = emit_type_name(node.obj.not_nil!)
          if node.args.empty?
            "&#{type_name}{}"
          else
            args = node.args.map { |arg| emit_expr(arg) }.join(", ")
            "func() *#{type_name} { tmp := &#{type_name}{}; tmp.initialize(#{args}); return tmp }()"
          end
        elsif node.obj.nil?
          "#{@backend.go_ident(node.name)}(#{node.args.map { |arg| emit_expr(arg) }.join(", ")})"
        elsif channel_type_reference?(node.obj.not_nil!) || channel_instance?(node.obj.not_nil!)
          emit_channel_call(node)
        elsif mutex_type_reference?(node.obj.not_nil!) || mutex_instance?(node.obj.not_nil!)
          emit_mutex_call(node)
        elsif condition_variable_type_reference?(node.obj.not_nil!) || condition_variable_instance?(node.obj.not_nil!)
          emit_condition_variable_call(node)
        else
          "#{emit_expr(node.obj.not_nil!)}.#{@backend.go_ident(node.name)}(#{node.args.map { |arg| emit_expr(arg) }.join(", ")})"
        end
      end

      private def emit_class_def(node : ClassDef) : Nil
        type_name = @backend.go_const_name(node.name.names.last)
        fields = [] of String
        body_nodes = node.body.is_a?(Expressions) ? node.body.as(Expressions).expressions : [node.body]
        body_nodes.each do |body_node|
          case body_node
          when InstanceVar
            fields << "#{@backend.go_ident(body_node.name.lchop("@"))} #{@backend.go_type_for(body_node.type?)}"
          when TypeDeclaration
            if var = body_node.var
              if var.is_a?(InstanceVar)
                fields << "#{@backend.go_ident(var.name.lchop("@"))} #{@backend.go_type_for_type_ref(body_node.declared_type)}"
              end
            end
          when Def
            method_defs << emit_method_def(type_name, body_node)
          end
        end
        fields = ["  _ struct{}"] if fields.empty?
        type_defs << <<-GO
          type #{type_name} struct {
          #{fields.join("\n")}
          }
        GO
      end

      private def emit_method_def(type_name : String, node : Def) : String
        args = node.args.map { |arg| "#{@backend.go_ident(arg.name)} #{@backend.go_type_for_arg(arg)}" }.join(", ")
        return_type = @backend.def_return_type(node)
        body = emit_function_body(node.body, returns_value: !return_type.nil?)
        if return_type
          <<-GO
            func (self *#{type_name}) #{@backend.go_ident(node.name)}(#{args}) #{return_type} {
            #{body}
            }
          GO
        else
          <<-GO
            func (self *#{type_name}) #{@backend.go_ident(node.name)}(#{args}) {
            #{body}
            }
          GO
        end
      end

      private def emit_top_level_def(node : Def) : String
        args = node.args.map { |arg| "#{@backend.go_ident(arg.name)} #{@backend.go_type_for_arg(arg)}" }.join(", ")
        return_type = @backend.def_return_type(node)
        body = emit_function_body(node.body, returns_value: !return_type.nil?)
        if return_type
          <<-GO
            func #{@backend.go_ident(node.name)}(#{args}) #{return_type} {
            #{body}
            }
          GO
        else
          <<-GO
            func #{@backend.go_ident(node.name)}(#{args}) {
            #{body}
            }
          GO
        end
      end

      private def emit_type_name(node : ASTNode) : String
        @backend.go_type_name_for(node)
      end

      private def channel_type_reference?(node : ASTNode) : Bool
        case node
        when Path then node.single?("Channel")
        when Generic then channel_type_reference?(node.name)
        else false
        end
      end

      private def mutex_type_reference?(node : ASTNode) : Bool
        node.is_a?(Path) && node.as(Path).single?("Mutex")
      end

      private def condition_variable_type_reference?(node : ASTNode) : Bool
        node.is_a?(Path) && node.as(Path).single?("ConditionVariable")
      end

      private def channel_instance?(node : ASTNode) : Bool
        type = node.type?
        type.is_a?(GenericClassInstanceType) && type.generic_type.name == "Channel"
      end

      private def mutex_instance?(node : ASTNode) : Bool
        type = node.type?
        type.is_a?(ClassType) && type.name == "Mutex"
      end

      private def condition_variable_instance?(node : ASTNode) : Bool
        type = node.type?
        type.is_a?(ClassType) && type.name == "ConditionVariable"
      end

      private def emit_channel_call(node : Call) : String
        case node.name
        when "new"
          elem_type = @backend.channel_element_type(node.obj.not_nil!)
          "runtime.NewChannel[#{elem_type}]()"
        when "send"
          arg = node.args[0]? || raise CompilerError.new("Channel#send expects one argument")
          elem_type = @backend.channel_element_type(node.obj.not_nil!)
          "runtime.ChannelSend[#{elem_type}](#{emit_expr(node.obj.not_nil!)}, #{emit_expr(arg)})"
        when "receive"
          elem_type = @backend.channel_element_type(node.obj.not_nil!)
          "runtime.ChannelReceive[#{elem_type}](#{emit_expr(node.obj.not_nil!)})"
        when "close"
          elem_type = @backend.channel_element_type(node.obj.not_nil!)
          "runtime.ChannelClose[#{elem_type}](#{emit_expr(node.obj.not_nil!)})"
        else
          raise CompilerError.new("Go backend does not yet support Channel##{node.name}")
        end
      end

      private def emit_mutex_call(node : Call) : String
        case node.name
        when "new"
          "runtime.NewMutex()"
        when "lock"
          "runtime.MutexLock(#{emit_expr(node.obj.not_nil!)})"
        when "unlock"
          "runtime.MutexUnlock(#{emit_expr(node.obj.not_nil!)})"
        when "synchronize"
          block = node.block || raise CompilerError.new("Mutex#synchronize requires a block")
          "runtime.MutexSynchronize(#{emit_expr(node.obj.not_nil!)}, func() {\n#{emit_node(block.body, "    ")}\n  })"
        else
          raise CompilerError.new("Go backend does not yet support Mutex##{node.name}")
        end
      end

      private def emit_condition_variable_call(node : Call) : String
        case node.name
        when "new"
          lock = node.args[0]? || raise CompilerError.new("ConditionVariable.new expects a lock")
          "runtime.NewConditionVariable(#{emit_expr(lock)})"
        when "wait"
          "runtime.ConditionVariableWait(#{emit_expr(node.obj.not_nil!)})"
        when "signal"
          "runtime.ConditionVariableSignal(#{emit_expr(node.obj.not_nil!)})"
        when "broadcast"
          "runtime.ConditionVariableBroadcast(#{emit_expr(node.obj.not_nil!)})"
        else
          raise CompilerError.new("Go backend does not yet support ConditionVariable##{node.name}")
        end
      end

      private def infix_call?(name : String) : Bool
        name.in?("+", "-", "*", "/", "%", "==", "!=", "<", "<=", ">", ">=", "&&", "||")
      end
    end
  end
end
