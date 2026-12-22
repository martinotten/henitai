# frozen_string_literal: true

module Henitai
  # Turns a list of source files into the subjects a run mutates, applying any
  # CLI subject patterns.
  #
  # With no patterns every resolved subject is kept. With patterns, each is
  # applied independently and the results concatenated, so overlapping patterns
  # can name the same subject twice — hence the de-duplication on
  # `[expression, source_file]` rather than on object identity. Expression alone
  # is not enough: the same expression can legitimately appear in two files.
  #
  # `Foo` selects only Foo itself, `Foo*` everything below it as well. When an
  # exact pattern leaves out nested namespaces, the user is told, because the
  # run would otherwise just test less than expected.
  class SubjectSelection
    def initialize(subject_resolver:, patterns:, warner: ->(message) { Kernel.warn(message) })
      @subject_resolver = subject_resolver
      @patterns = patterns
      @warner = warner
    end

    def resolve(source_files)
      subjects = @subject_resolver.resolve_from_files(source_files)
      return subjects if pattern_expressions.empty?

      pattern_expressions.each { |expression| hint_at_nested_namespaces(subjects, expression) }
      unique(pattern_expressions.flat_map { |expression| @subject_resolver.apply_pattern(subjects, expression) })
    end

    def unique(subjects)
      subjects.uniq { |subject| [subject.expression, subject.source_file] }
    end

    private

    def pattern_expressions = Array(@patterns).map(&:expression)

    # Only an exact namespace can be the start of a nested one: "Foo*" and
    # "Foo#bar" never are, so they need no check of their own.
    def hint_at_nested_namespaces(subjects, expression)
      nested = subjects.map(&:namespace).uniq.count { |name| name.to_s.start_with?("#{expression}::") }
      return if nested.zero?

      @warner.call("henitai: #{expression} matches only #{expression} itself; " \
                   "use '#{expression}*' to include the classes and modules below it (#{nested})")
    end
  end
end
