require "../spec_helper"

describe "Crystal Go backend" do
  it "generates go for puts" do
    source = <<-CRYSTAL
      puts "hello"
    CRYSTAL

    with_tempdir("go_backend") do
      dir = Dir.current
      input = File.join(dir, "hello.cr")
      File.write(input, source)

      compiler = Crystal::Compiler.new
      compiler.backend = Crystal::BackendKind::Go
      compiler.no_cleanup = true
      compiler.color = false
      compiler.compile(Crystal::Compiler::Source.new(input, source), File.join(dir, "out"))

      File.exists?(File.join(dir, "out", "main.go")).should be_true
      Process.run("go", {"build", "-buildvcs=false", "."}, chdir: File.join(dir, "out"), env: {"GOCACHE" => "/tmp/go-build-cache"}).success?.should be_true
    end
  end

  it "generates go for a small function" do
    source = <<-CRYSTAL
      def add(x : Int32, y : Int32)
        x + y
      end

      puts add(1, 2)
    CRYSTAL

    with_tempdir("go_backend_fn") do
      dir = Dir.current
      input = File.join(dir, "hello.cr")
      File.write(input, source)

      compiler = Crystal::Compiler.new
      compiler.backend = Crystal::BackendKind::Go
      compiler.no_cleanup = true
      compiler.color = false
      compiler.compile(Crystal::Compiler::Source.new(input, source), File.join(dir, "out"))

      File.exists?(File.join(dir, "out", "main.go")).should be_true
      Process.run("go", {"build", "-buildvcs=false", "."}, chdir: File.join(dir, "out"), env: {"GOCACHE" => "/tmp/go-build-cache"}).success?.should be_true
    end
  end

  it "generates go for a struct with typed ivars" do
      source = <<-CRYSTAL
      struct Point
        @x : Int32
        @y : Int32

        def initialize(@x : Int32, @y : Int32)
        end
      end
    CRYSTAL

    with_tempdir("go_backend_struct") do
      dir = Dir.current
      input = File.join(dir, "point.cr")
      File.write(input, source)

      compiler = Crystal::Compiler.new
      compiler.backend = Crystal::BackendKind::Go
      compiler.no_cleanup = true
      compiler.color = false
      compiler.compile(Crystal::Compiler::Source.new(input, source), File.join(dir, "out"))

      main_file = File.read(File.join(dir, "out", "main.go"))
      main_file.includes?("type Point struct").should be_true
      main_file.includes?("x int").should be_true
      main_file.includes?("y int").should be_true
      Process.run("go", {"build", "-buildvcs=false", "."}, chdir: File.join(dir, "out"), env: {"GOCACHE" => "/tmp/go-build-cache"}).success?.should be_true
    end
  end

  it "generates go for initialize and ivar access" do
    source = <<-CRYSTAL
      class Point
        @x : Int32
        @y : Int32

        def initialize(@x : Int32, @y : Int32)
        end

        def sum
          @x + @y
        end
      end

      p = Point.new(1, 2)
      puts p.sum
    CRYSTAL

    with_tempdir("go_backend_init") do
      dir = Dir.current
      input = File.join(dir, "point.cr")
      File.write(input, source)

      compiler = Crystal::Compiler.new
      compiler.backend = Crystal::BackendKind::Go
      compiler.no_cleanup = true
      compiler.color = false
      compiler.compile(Crystal::Compiler::Source.new(input, source), File.join(dir, "out"))

      main_file = File.read(File.join(dir, "out", "main.go"))
      main_file.includes?("func (self *Point) initialize").should be_true
      main_file.includes?("self.x =").should be_true
      main_file.includes?("self.y =").should be_true
      main_file.includes?("func (self *Point) sum").should be_true
      Process.run("go", {"build", "-buildvcs=false", "."}, chdir: File.join(dir, "out"), env: {"GOCACHE" => "/tmp/go-build-cache"}).success?.should be_true
    end
  end

  it "generates go for typed channels" do
    source = <<-CRYSTAL
      channel = Channel(Int32).new
      spawn do
        channel.send(7)
      end

      puts channel.receive
    CRYSTAL

    with_tempdir("go_backend_channel") do
      dir = Dir.current
      input = File.join(dir, "channel.cr")
      File.write(input, source)

      compiler = Crystal::Compiler.new
      compiler.backend = Crystal::BackendKind::Go
      compiler.no_cleanup = true
      compiler.color = false
      compiler.compile(Crystal::Compiler::Source.new(input, source), File.join(dir, "out"))

      main_file = File.read(File.join(dir, "out", "main.go"))
      main_file.includes?("runtime.NewChannel[int]()").should be_true
      main_file.includes?("runtime.ChannelSend[int]").should be_true
      main_file.includes?("runtime.ChannelReceive[int]").should be_true
      Process.run("go", {"build", "-buildvcs=false", "."}, chdir: File.join(dir, "out"), env: {"GOCACHE" => "/tmp/go-build-cache"}).success?.should be_true
    end
  end

  it "generates go for mutex and condition variable" do
    source = <<-CRYSTAL
      lock = Mutex.new
      lock.synchronize do
        # no-op
      end
    CRYSTAL

    with_tempdir("go_backend_sync") do
      dir = Dir.current
      input = File.join(dir, "sync.cr")
      File.write(input, source)

      compiler = Crystal::Compiler.new
      compiler.backend = Crystal::BackendKind::Go
      compiler.no_cleanup = true
      compiler.color = false
      compiler.compile(Crystal::Compiler::Source.new(input, source), File.join(dir, "out"))

      main_file = File.read(File.join(dir, "out", "main.go"))
      main_file.includes?("runtime.NewMutex()").should be_true
      main_file.includes?("runtime.MutexSynchronize").should be_true
      Process.run("go", {"build", "-buildvcs=false", "."}, chdir: File.join(dir, "out"), env: {"GOCACHE" => "/tmp/go-build-cache"}).success?.should be_true
    end
  end

  it "generates go and runs with expected output" do
    source = <<-CRYSTAL
      def double(x : Int32)
        x * 2
      end

      puts double(21)
    CRYSTAL

    with_tempdir("go_backend_e2e") do
      dir = Dir.current
      input = File.join(dir, "hello.cr")
      File.write(input, source)

      compiler = Crystal::Compiler.new
      compiler.backend = Crystal::BackendKind::Go
      compiler.no_cleanup = true
      compiler.color = false
      output_dir = File.join(dir, "out")
      compiler.compile(Crystal::Compiler::Source.new(input, source), output_dir)

      # Build the Go binary
      temp_exe = File.join(dir, "go-run-exe")
      build_result = Process.run("go", {"build", "-buildvcs=false", "-o", temp_exe, "."},
        chdir: output_dir, env: {"GOCACHE" => "/tmp/go-build-cache"})
      build_result.success?.should be_true

      # Run and check output
      output = IO::Memory.new
      Process.run(temp_exe, output: output,
        env: {"GOCACHE" => "/tmp/go-build-cache"})
      output.to_s.strip.should eq("42")

      File.delete?(temp_exe)
    end
  end

end
