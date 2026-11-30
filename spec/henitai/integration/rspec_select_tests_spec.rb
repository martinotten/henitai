# frozen_string_literal: true

require "fileutils"
require "spec_helper"
require "tmpdir"

RSpec.describe Henitai::Integration::Rspec do
  def write_files(base, files)
    files.each do |path, content|
      full = File.join(base, path)
      FileUtils.mkdir_p(File.dirname(full))
      File.write(full, content)
    end
  end

  def subject_for(source_file)
    Henitai::Subject.new(
      namespace: "Sample::Thing",
      method_name: "value",
      method_type: :instance,
      source_location: { file: source_file, range: nil }
    )
  end

  def sample_project_files
    {
      "lib/sample.rb" => "class Sample::Thing; end\n",
      "spec/models/sample_spec.rb" => "RSpec.describe Sample::Thing do\nend\n"
    }
  end

  it "selects spec files whose descriptions mention the subject" do
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, "spec/models"))
      FileUtils.mkdir_p(File.join(dir, "lib"))
      File.write(File.join(dir, "spec/models/sample_spec.rb"), <<~RUBY)
        RSpec.describe Sample::Thing do
        end
      RUBY
      File.write(File.join(dir, "lib/sample.rb"), "class Sample::Thing; end")

      Dir.chdir(dir) do
        subject = Henitai::Subject.new(
          namespace: "Sample::Thing",
          method_name: "value",
          method_type: :instance,
          source_location: {
            file: File.join(dir, "lib/sample.rb"),
            range: nil
          }
        )

        expect(described_class.new.select_tests(subject))
          .to eq(["spec/models/sample_spec.rb"])
      end
    end
  end

  it "prefers direct matches over unrelated fallback candidates" do
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, "spec/models"))
      FileUtils.mkdir_p(File.join(dir, "lib"))
      File.write(File.join(dir, "spec/models/sample_spec.rb"), <<~RUBY)
        RSpec.describe Sample::Thing do
        end
      RUBY
      File.write(File.join(dir, "spec/models/unrelated_spec.rb"), <<~RUBY)
        RSpec.describe UnrelatedThing do
        end
      RUBY
      File.write(File.join(dir, "lib/sample.rb"), "class Sample::Thing; end")

      Dir.chdir(dir) do
        subject = Henitai::Subject.new(
          namespace: "Sample::Thing",
          method_name: "value",
          method_type: :instance,
          source_location: {
            file: File.join(dir, "lib/sample.rb"),
            range: nil
          }
        )

        expect(described_class.new.select_tests(subject))
          .to eq(["spec/models/sample_spec.rb"])
      end
    end
  end

  it "falls back to spec files that transitively require the source file" do
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, "spec/models"))
      FileUtils.mkdir_p(File.join(dir, "spec/support"))
      FileUtils.mkdir_p(File.join(dir, "lib"))
      File.write(File.join(dir, "spec/models/sample_spec.rb"), <<~RUBY)
        require_relative "../support/sample_helper"

        RSpec.describe OtherThing do
        end
      RUBY
      File.write(File.join(dir, "spec/support/sample_helper.rb"), <<~RUBY)
        require_relative "../../lib/sample"
      RUBY
      File.write(File.join(dir, "lib/sample.rb"), "class Sample::Thing; end")

      Dir.chdir(dir) do
        subject = Henitai::Subject.new(
          namespace: "Sample::Thing",
          method_name: "value",
          method_type: :instance,
          source_location: {
            file: File.join(dir, "lib/sample.rb"),
            range: nil
          }
        )

        expect(described_class.new.select_tests(subject))
          .to eq(["spec/models/sample_spec.rb"])
      end
    end
  end

  it "falls back to all spec files when no tests reference the source file" do
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, "spec/models"))
      FileUtils.mkdir_p(File.join(dir, "lib"))
      File.write(File.join(dir, "spec/models/alpha_spec.rb"), <<~RUBY)
        RSpec.describe Alpha do
        end
      RUBY
      File.write(File.join(dir, "spec/models/beta_spec.rb"), <<~RUBY)
        RSpec.describe Beta do
        end
      RUBY
      File.write(File.join(dir, "lib/sample.rb"), "class Sample::Thing; end")

      Dir.chdir(dir) do
        subject = Henitai::Subject.new(
          namespace: "Sample::Thing",
          method_name: "value",
          method_type: :instance,
          source_location: {
            file: File.join(dir, "lib/sample.rb"),
            range: nil
          }
        )

        expect(described_class.new.select_tests(subject))
          .to match_array(%w[spec/models/alpha_spec.rb spec/models/beta_spec.rb])
      end
    end
  end

  it "returns no fallback specs when the subject has no source file" do
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, "spec/models"))
      File.write(File.join(dir, "spec/models/sample_spec.rb"), <<~RUBY)
        RSpec.describe Unrelated do
        end
      RUBY

      Dir.chdir(dir) do
        subject = Henitai::Subject.new(namespace: "Unknown", method_name: "value")

        expect(described_class.new.select_tests(subject)).to eq([])
      end
    end
  end

  it "handles cyclic fallback requires without widening the match" do
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, "spec/models"))
      FileUtils.mkdir_p(File.join(dir, "spec/support"))
      FileUtils.mkdir_p(File.join(dir, "lib"))
      File.write(File.join(dir, "spec/models/cyclic_spec.rb"), <<~RUBY)
        require_relative "../support/cycle_helper"

        RSpec.describe Other do
        end
      RUBY
      File.write(File.join(dir, "spec/support/cycle_helper.rb"), <<~RUBY)
        require_relative "../models/cyclic_spec"
        require_relative "../../lib/sample"
      RUBY
      File.write(File.join(dir, "spec/models/unrelated_spec.rb"), "RSpec.describe Unrelated; end\n")
      source_file = File.join(dir, "lib/sample.rb")
      File.write(source_file, "class Sample::Thing; end\n")

      Dir.chdir(dir) do
        subject = Henitai::Subject.new(
          namespace: "Unknown",
          method_name: "value",
          source_location: { file: source_file, range: nil }
        )

        expect(described_class.new.select_tests(subject)).to eq(["spec/models/cyclic_spec.rb"])
      end
    end
  end

  it "follows plain requires through the load path during fallback selection" do
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, "spec/models"))
      FileUtils.mkdir_p(File.join(dir, "load_path_helpers"))
      FileUtils.mkdir_p(File.join(dir, "lib"))

      File.write(File.join(dir, "spec/models/widget_spec.rb"), <<~RUBY)
        require "sample_helper"

        RSpec.describe Widget do
        end
      RUBY

      File.write(File.join(dir, "spec/models/other_spec.rb"), <<~RUBY)
        RSpec.describe Other do
        end
      RUBY

      File.write(File.join(dir, "load_path_helpers/sample_helper.rb"), <<~RUBY)
        require_relative "../lib/sample"
      RUBY

      source_file = File.join(dir, "lib/sample.rb")
      File.write(source_file, "class Sample::Thing; end")

      original_load_path = $LOAD_PATH.dup
      $LOAD_PATH.unshift(File.join(dir, "load_path_helpers"))

      Dir.chdir(dir) do
        subject = Henitai::Subject.new(
          namespace: "Example",
          method_name: "value",
          method_type: :instance,
          source_location: {
            file: source_file,
            range: nil
          }
        )

        expect(described_class.new.select_tests(subject))
          .to eq(["spec/models/widget_spec.rb"])
      end
    ensure
      $LOAD_PATH.replace(original_load_path)
    end
  end

  it "follows a plain require that names the source only inside the required file" do
    Dir.mktmpdir do |dir|
      helper = <<~RUBY
        require_relative "../lib/sample"
      RUBY
      widget_spec = <<~RUBY
        require "widget_helper"

        RSpec.describe Widget do
        end
      RUBY
      write_files(dir,
                  "lib/sample.rb" => "class Sample::Thing; end\n",
                  "load_path_helpers/widget_helper.rb" => helper,
                  "spec/models/widget_spec.rb" => widget_spec,
                  "spec/models/other_spec.rb" => "RSpec.describe Other do\nend\n")

      Dir.chdir(dir) do
        original_load_path = $LOAD_PATH.dup
        $LOAD_PATH.unshift(File.join(dir, "load_path_helpers"))

        expect(described_class.new.select_tests(subject_for(File.join(dir, "lib/sample.rb"))))
          .to eq(["spec/models/widget_spec.rb"])
      ensure
        $LOAD_PATH.replace(original_load_path)
      end
    end
  end

  it "leaves spec files named by an .rspec exclude pattern out of the selection" do
    Dir.mktmpdir do |dir|
      write_files(dir, sample_project_files.merge(
                         ".rspec" => "--exclude-pattern spec/fixtures/**/*_spec.rb\n",
                         "spec/fixtures/sample_spec.rb" => "RSpec.describe Sample::Thing do\nend\n"
                       ))

      Dir.chdir(dir) do
        expect(described_class.new.select_tests(subject_for(File.join(dir, "lib/sample.rb"))))
          .to eq(["spec/models/sample_spec.rb"])
      end
    end
  end

  it "leaves spec files named by an .rspec exclude pattern out of the test files" do
    Dir.mktmpdir do |dir|
      write_files(dir, sample_project_files.merge(
                         ".rspec" => "--exclude-pattern spec/fixtures/**/*_spec.rb\n",
                         "spec/fixtures/sample_spec.rb" => "RSpec.describe Sample::Thing do\nend\n"
                       ))

      Dir.chdir(dir) do
        expect(described_class.new.test_files).to eq(["spec/models/sample_spec.rb"])
      end
    end
  end

  it "ignores .rspec directives that are not exclude patterns" do
    Dir.mktmpdir do |dir|
      write_files(dir, sample_project_files.merge(
                         ".rspec" => "--require spec_helper\n--format documentation\n"
                       ))

      Dir.chdir(dir) do
        expect(described_class.new.test_files).to eq(["spec/models/sample_spec.rb"])
      end
    end
  end

  # KNOWN BUG — reported, deliberately not fixed here. RSpec shell-splits
  # every .rspec line (RSpec::Core::ConfigurationOptions#args_from_options_file)
  # and turns comma-separated patterns into a brace glob
  # (Configuration#file_glob_from), so `--exclude-pattern "spec/fixtures/**/*_spec.rb"`
  # is valid there. #rspec_exclude_patterns keeps the quotes and the commas
  # inside one literal glob, Dir.glob then matches nothing, and the exclusion
  # is silently lost: henitai selects spec files RSpec never runs, which can
  # turn an excluded failing spec into a false kill. Pending so the suite stays
  # green; it turns red as soon as the parser matches RSpec's value handling.
  it "honours a quoted .rspec exclude pattern the way RSpec does" do
    pending "rspec_exclude_patterns does not shell-split .rspec values"

    Dir.mktmpdir do |dir|
      write_files(dir, sample_project_files.merge(
                         ".rspec" => "--exclude-pattern \"spec/fixtures/**/*_spec.rb\"\n",
                         "spec/fixtures/sample_spec.rb" => "RSpec.describe Sample::Thing do\nend\n"
                       ))

      Dir.chdir(dir) do
        expect(described_class.new.test_files).to eq(["spec/models/sample_spec.rb"])
      end
    end
  end

  it "keeps the readable matches when a candidate spec file cannot be read" do
    Dir.mktmpdir do |dir|
      write_files(dir, sample_project_files.merge(
                         "spec/models/broken_spec.rb" => "RSpec.describe Broken do\nend\n"
                       ))
      allow(File).to receive(:read).and_call_original
      allow(File).to receive(:read).with("spec/models/broken_spec.rb").and_raise(Errno::EACCES)

      Dir.chdir(dir) do
        expect(described_class.new.select_tests(subject_for(File.join(dir, "lib/sample.rb"))))
          .to eq(["spec/models/sample_spec.rb"])
      end
    end
  end

  it "falls back to every spec file when a candidate cannot be read while scanning requires" do
    Dir.mktmpdir do |dir|
      write_files(dir,
                  "lib/sample.rb" => "class Sample::Thing; end\n",
                  "spec/models/alpha_spec.rb" => "RSpec.describe Alpha do\nend\n",
                  "spec/models/broken_spec.rb" => "RSpec.describe Broken do\nend\n")
      allow(File).to receive(:read).and_call_original
      allow(File).to receive(:read).with("spec/models/broken_spec.rb").and_raise(Errno::EACCES)

      Dir.chdir(dir) do
        expect(described_class.new.select_tests(subject_for(File.join(dir, "lib/sample.rb"))))
          .to match_array(%w[spec/models/alpha_spec.rb spec/models/broken_spec.rb])
      end
    end
  end
end
