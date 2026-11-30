# frozen_string_literal: true

require "prism"
require "rbconfig"
require "spec_helper"
require "tmpdir"

# The integration subtree is not in lib/henitai.rb's autoload table, so a file
# under lib/henitai/integration/ can only rely on what it requires itself.
# integration.rb used to load the whole subtree and the collaborators borrowed
# from that list: rspec_process_runner.rb called FileUtils.mkdir_p with no
# require at all and worked only because the facade happened to load
# "fileutils" first. This pins the invariant by requiring every file on its
# own in a child process and checking that the constants it names resolve.
#
# Spawns a Ruby child per file, so it is a process spec: excluded from mutant
# children (see .henitai.yml test_excludes) and from bin/verify-process-free-specs.
# rubocop:disable RSpec/DescribeClass
RSpec.describe "Integration require hygiene" do
  def root = File.expand_path("../..", __dir__)

  def integration_files
    Dir[File.join(root, "lib/henitai/integration.rb")] +
      Dir[File.join(root, "lib/henitai/integration/**/*.rb")]
  end

  # ::Minitest is the gem's module, not Integration::Minitest; the reporters
  # name it and get it from the minitest gem.
  # ::ActiveRecord::Base is Rails' class, not Integration::Base; the slot
  # database reconnect names it and gets it from the booted application.
  def gem_constants = %w[Base Minitest].freeze

  def stdlib_constants
    %w[
      Benchmark Coverage Digest ERB Etc FileUtils Find JSON Open3 Pathname
      SecureRandom Set Shellwords Socket StringIO Tempfile Timeout WeakRef YAML
    ]
  end

  def nodes_of(path)
    nodes = []
    walk(Prism.parse_file(path).value) { |node| nodes << node }
    nodes
  end

  def walk(node, &block)
    yield node
    node.compact_child_nodes.each { |child| walk(child, &block) }
  end

  # @return [Array(Array<String>, Array<String>)] constants the file names and
  #   constants it declares itself
  def constants_of(path)
    nodes = nodes_of(path)
    [nodes.flat_map { |node| referenced_names(node) }.uniq, nodes.filter_map { |node| declared_name(node) }.uniq]
  end

  def referenced_names(node)
    case node
    when Prism::ConstantReadNode, Prism::ConstantWriteNode then [node.name.to_s]
    when Prism::ConstantPathNode then constant_path_names(node)
    else []
    end
  end

  def constant_path_names(node)
    parent = node.parent
    parent.is_a?(Prism::ConstantReadNode) ? [node.name.to_s, parent.name.to_s] : [node.name.to_s]
  end

  def declared_name(node)
    return nil unless node.is_a?(Prism::ModuleNode) || node.is_a?(Prism::ClassNode)

    node.constant_path.name.to_s
  end

  # Constants defined by a file of this subtree, and the files defining them.
  def sibling_owners
    @sibling_owners ||= integration_files.each_with_object(Hash.new { |hash, name| hash[name] = [] }) do |path, owners|
      constants_of(path).last.each { |name| owners[name] << File.expand_path(path) }
    end
  end

  # Constants the file names but must not expect from someone else.
  def dependencies(path)
    referenced, declared = constants_of(path)
    internal = (referenced & sibling_owners.keys) - declared - gem_constants
    [internal.to_h { |name| [name, sibling_owners[name]] }, referenced & stdlib_constants]
  end

  # Requires the file alone and reports which of the given constants are still
  # unresolved, plus any failure to load it.
  def probe(path, internal, stdlib)
    feature = File.expand_path(path).delete_prefix("#{root}/lib/").delete_suffix(".rb")
    out, status = run_probe(feature, internal, stdlib)
    return ["does not load: #{out.strip.lines.first.to_s.strip}"] unless status.success?

    out.strip.split("|").reject(&:empty?).flat_map { |names| names.split(",") }
  end

  def run_probe(feature, internal, stdlib)
    Dir.mktmpdir do |dir|
      script = File.join(dir, "probe.rb")
      File.write(script, probe_source(feature, internal, stdlib))
      Open3.capture2e(RbConfig.ruby, "-I", File.join(root, "lib"), script)
    end
  end

  def probe_source(feature, internal, stdlib)
    <<~RUBY
      begin
        require #{feature.dump}
      rescue Exception => e
        print "\#{e.class}: \#{e.message.lines.first.to_s.strip}"
        exit 1
      end
      loaded = $LOADED_FEATURES
      owners = #{internal.inspect}
      missing_internal = owners.reject { |_, files| files.any? { |file| loaded.include?(file) } }.keys
      missing_stdlib = #{stdlib.inspect}.reject { |name| Object.const_defined?(name) }
      print [missing_internal.join(","), missing_stdlib.join(",")].join("|")
    RUBY
  end

  it "lets every integration file name a sibling or a stdlib constant it requires itself" do
    failures = integration_files.sort.filter_map do |path|
      internal, stdlib = dependencies(path)
      next if internal.empty? && stdlib.empty?

      missing = probe(path, internal, stdlib)
      "#{path.delete_prefix("#{root}/")}: #{missing.join(', ')}" if missing.any?
    end

    expect(failures).to eq([])
  end

  # The facade must not become the load-order provider again: it may require
  # what Integration::Rspec names, plus the Minitest adapter it has to register.
  it "keeps the facade's require list to what Integration::Rspec names" do
    source = File.read(File.join(root, "lib/henitai/integration.rb"))
    required = source.scan(%r{^require_relative "(integration/\w+)"}o).flatten.sort

    expect(required).to eq(
      %w[
        integration/base
        integration/baseline_suite_run
        integration/minitest
        integration/mutant_run_support
        integration/rspec_child_runner
        integration/rspec_preload
        integration/rspec_test_selection
      ]
    )
  end
end
# rubocop:enable RSpec/DescribeClass
