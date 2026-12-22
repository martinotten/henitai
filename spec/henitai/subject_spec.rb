# frozen_string_literal: true

require "spec_helper"

RSpec.describe Henitai::Subject do
  it "parses class method expressions" do
    subject = described_class.parse("Foo::Bar.baz")

    expect(subject.expression).to eq("Foo::Bar.baz")
  end

  it "parses predicate, bang, setter and operator method names" do
    expressions = %w[Foo#empty? Foo#save! Foo#name= Foo#== Foo#[] Foo::Bar.<=>]

    expect(expressions.map { |expression| described_class.parse(expression).method_name })
      .to eq(%w[empty? save! name= == [] <=>])
  end

  it "parses wildcard expressions" do
    subject = described_class.parse("Foo::Bar*")

    expect(subject.expression).to eq("Foo::Bar*")
  end

  it "keeps a namespace without a wildcard apart from one with it", :aggregate_failures do
    exact = described_class.parse("Foo::Bar")
    wildcard = described_class.parse("Foo::Bar*")

    expect([exact.expression, exact.exact_namespace?, exact.wildcard?]).to eq(["Foo::Bar", true, false])
    expect([wildcard.exact_namespace?, wildcard.wildcard?]).to eq([false, true])
  end

  it "treats a method expression as neither an exact namespace nor a wildcard" do
    subject = described_class.parse("Foo::Bar#baz")

    expect([subject.exact_namespace?, subject.wildcard?]).to eq([false, false])
  end

  it "initializes from explicit namespace metadata" do
    subject = described_class.new(
      namespace: "Foo::Bar",
      method_name: "baz",
      method_type: :class,
      source_location: {
        file: "foo/bar.rb",
        range: 12..18
      }
    )

    expect([subject.source_file, subject.source_range]).to eq(
      ["foo/bar.rb", 12..18]
    )
  end

  it "rejects unknown keyword options" do
    expect do
      described_class.new(namespace: "Foo", method_name: "bar", unsupported: true)
    end.to raise_error(ArgumentError, /unknown keyword: :unsupported/)
  end
end
