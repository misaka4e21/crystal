module Crystal
  class GoBackend < Backend
    # Maps Crystal types to Go types.
    # Responsible for: go_type_for, go_type_for_type_ref, go_type_for_arg,
    #   channel_element_type, emit_type_name, zero_value_for, def_return_type
    class TypeMapper
      def initialize(@backend : GoBackend)
      end

      def go_type_for(node : ASTNode?) : String
        return "any" unless node

        type = node.type?
        return "any" unless type

        go_type_for(type)
      end

      def go_type_for(type : Type?) : String
        return "any" unless type

        return "bool" if type.is_a?(BoolType)
        return "int" if type.is_a?(IntegerType)
        return "float64" if type.is_a?(FloatType)
        return "rune" if type.is_a?(CharType)
        return "string" if type == type.program.string
        return "struct{}" if type.is_a?(NilType)

        go_const_name(type.to_s.split("::"))
      end

      def go_type_for_arg(arg : Arg) : String
        if restriction = arg.restriction
          return go_type_for_type_ref(restriction)
        end
        go_type_for(arg.type?)
      end

      def go_type_for_type_ref(node : ASTNode) : String
        case node
        when Path
          case node.names.last
          when "Bool"   then "bool"
          when "Int8", "Int16", "Int32", "Int64", "Int128",
               "UInt8", "UInt16", "UInt32", "UInt64", "UInt128" then "int"
          when "Float32", "Float64" then "float64"
          when "Char"   then "rune"
          when "String" then "string"
          when "Nil"    then "struct{}"
          else
            go_const_name(node.names)
          end
        when Generic
          go_type_name_for(node)
        else
          go_type_for(node.type?)
        end
      end

      def go_type_name_for(node : ASTNode) : String
        case node
        when Path
          go_const_name(node.names)
        when Var
          go_ident(node.name)
        when Generic
          base = go_type_name_for(node.name)
          if node.name.is_a?(Path) && node.name.as(Path).single?("Channel")
            base = "runtime.Channel"
          end
          "#{base}[#{node.type_vars.map { |type_var| go_type_for_type_ref(type_var) }.join(", ")}]"
        else
          raise CompilerError.new("Go backend does not yet support #{node.class_desc} as a type reference")
        end
      end

      def channel_element_type(node : ASTNode) : String
        if node.is_a?(Generic)
          generic = node.as(Generic)
          if generic.type_vars.size == 1
            return go_type_for_type_ref(generic.type_vars.first)
          end
        end

        type = node.type?
        if type && type.is_a?(GenericClassInstanceType)
          type = type.as(GenericClassInstanceType)
          if arg = type.type_vars["T"]?
            return go_type_for(arg.type?)
          end
        end
        "any"
      end

      def zero_value_for(type : Type?) : String
        return "nil" unless type

        return "false" if type.is_a?(BoolType)
        return "0" if type.is_a?(IntegerType) || type.is_a?(FloatType)
        return "'\\x00'" if type.is_a?(CharType)
        return %("") if type == type.program.string
        "nil"
      end

      def def_return_type(node : Def) : String?
        return nil if node.name == "initialize"

        if return_type = node.return_type
          return go_type_for_type_ref(return_type)
        end

        type = node.type?
        type ||= node.body.type?
        go_type = go_type_for(type)
        return "any" if go_type == "struct{}" || go_type == "any"
        go_type
      end

      private def go_const_name(path : Array(String)) : String
        path.last.gsub(/[^a-zA-Z0-9_]/, "_")
      end

      private def go_const_name(name : String) : String
        name.gsub(/[^a-zA-Z0-9_]/, "_")
      end

      private def go_ident(name : String) : String
        name.gsub(/[^a-zA-Z0-9_]/, "_")
      end
    end
  end
end
