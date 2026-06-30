module Crystal
  abstract class Backend
    abstract def kind : BackendKind
    abstract def generate(program : Program, node : ASTNode, output_filename : String) : Nil
  end
end
