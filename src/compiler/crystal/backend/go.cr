require "file_utils"
require "./go/type_mapper"
require "./go/runtime"
require "./go/emitter"

module Crystal
  class GoBackend < Backend
    getter output_dir : String?
    @type_mapper : TypeMapper?
    @emitter : Emitter?

    def initialize
      type_mapper = TypeMapper.new(self)
      @type_mapper = type_mapper
      @emitter = Emitter.new(self, type_mapper)
      @output_dir = nil
    end

    def type_mapper : TypeMapper
      @type_mapper.not_nil!
    end

    def emitter : Emitter
      @emitter.not_nil!
    end

    def kind : BackendKind
      BackendKind::Go
    end

    def generate(program : Program, node : ASTNode, output_filename : String) : Nil
      dir = prepare_output_dir(output_filename)
      runtime_dir = File.join(dir, "runtime")
      FileUtils.mkdir_p(runtime_dir)

      File.write(File.join(dir, "go.mod"), <<-GO)
        module crystal_generated

        go 1.22
      GO

      File.write(File.join(runtime_dir, "runtime.go"), Runtime.source)
      File.write(File.join(dir, "main.go"), generate_main(node))
    end

    def go_type_for(node : ASTNode?) : String
      type_mapper.go_type_for(node)
    end

    def go_type_for(type : Type?) : String
      type_mapper.go_type_for(type)
    end

    def go_type_for_arg(arg : Arg) : String
      type_mapper.go_type_for_arg(arg)
    end

    def go_type_for_type_ref(node : ASTNode) : String
      type_mapper.go_type_for_type_ref(node)
    end

    def go_type_name_for(node : ASTNode) : String
      type_mapper.go_type_name_for(node)
    end

    def channel_element_type(node : ASTNode) : String
      type_mapper.channel_element_type(node)
    end

    def zero_value_for(type : Type?) : String
      type_mapper.zero_value_for(type)
    end

    def def_return_type(node : Def) : String?
      type_mapper.def_return_type(node)
    end

    def go_ident(name : String) : String
      name.gsub(/[^a-zA-Z0-9_]/, "_")
    end

    def go_const_name(name : String) : String
      name.gsub(/[^a-zA-Z0-9_]/, "_")
    end

    private def prepare_output_dir(output_filename : String) : String
      dir = File.extname(output_filename) == ".go" ? output_filename.rchop(".go") : output_filename
      FileUtils.mkdir_p(dir)
      @output_dir = dir
      dir
    end

    private def generate_main(node : ASTNode) : String
      emitter.reset
      emitter.emit_program(node)
      imports = [] of String
      imports << %("fmt") if emitter.needs_fmt?
      imports << %("crystal_generated/runtime")
      <<-GO
        package main

        import (
        #{imports.map { |imp| "          #{imp}" }.join("\n")}
        )

        func main() {
          _ = runtime.IgnoreNil
        #{emitter.top_level_lines.join("\n")}
        }

        #{emitter.type_defs.join("\n\n")}
        #{emitter.method_defs.join("\n\n")}
      GO
    end
  end
end
