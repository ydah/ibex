# frozen_string_literal: true

require_relative "../test_helper"

# Starts from the values of real repairs and changes one field at a time.
class SyntaxRepairValueTest < Minitest::Test
  Runtime = Ibex::Runtime
  SOURCE = <<~GRAMMAR
    class RepairValueParser
    pragma cst
    token NUM PLUS
    lexer
      skip / +/
      NUM /[0-9]+/
      PLUS '+'
    end
    rule
    start: NUM PLUS NUM
    end
  GRAMMAR
  INSERT = { kind: :insert, position: 0, token_id: 0, token_name: "PLUS", cost: 1, start_byte: 0, end_byte: 0,
             original_text: "", replacement_text: "+" }.freeze
  DELETE = INSERT.merge(kind: :delete, end_byte: 2, original_text: "é", replacement_text: "").freeze

  def test_an_edit_accepts_the_smallest_values_and_returns_them
    [INSERT, INSERT.merge(replacement_text: nil), INSERT.merge(position: 3, token_id: 4, start_byte: 5, end_byte: 5),
     DELETE, DELETE.merge(kind: :replace, replacement_text: "+")].each do |fields|
      edit = Runtime::SyntaxRepairEdit.new(**fields)
      binary = fields.merge(original_text: fields[:original_text].b, replacement_text: fields[:replacement_text]&.b)

      assert_equal binary, edit.to_h
      assert_equal(binary, fields.keys.to_h { |name| [name, edit.public_send(name)] })
    end
  end

  def test_an_edit_rejects_each_wrong_field
    {
      "unknown syntax repair edit" => { kind: [:move, nil, "insert"] },
      "position must be nonnegative" => { position: [-1, 1.0, nil] },
      "token id must be nonnegative" => { token_id: [-1, 1.0, nil] },
      "token name must be a nonempty" => { token_name: ["", :PLUS, [1], nil] },
      "cost must be positive" => { cost: [0, -1, 1.0, nil] },
      "byte range is invalid" => { start_byte: [-1, 0.0, nil, 3], end_byte: [-1, 2.0, nil] },
      "text must be String values" => { original_text: [:ab, nil], replacement_text: [:a, 1] },
      "empty replacement" => { replacement_text: ["+", nil] },
      "does not match its byte range" => { original_text: ["", "a", "abc"], end_byte: [1, 3] }
    }.each { |message, changes| assert_rejected(message, Runtime::SyntaxRepairEdit, DELETE, changes) }
    assert_rejected("empty source range", Runtime::SyntaxRepairEdit, INSERT, end_byte: [1], original_text: ["a"])
  end

  def test_a_plan_requires_the_edits_of_its_runtime_plan
    plan = repair("+").plan
    fields = { runtime_plan: plan.runtime_plan, edits: plan.edits }
    edit = plan.edits.first.to_h
    others = [{ kind: :replace }, { position: edit[:position] + 1 }, { token_id: edit[:token_id] + 1 },
              { token_name: "OTHER" }, { cost: edit[:cost] + 1 }].map do |change|
      [Runtime::SyntaxRepairEdit.new(**edit, **change)]
    end

    assert_equal [plan.runtime_plan.cost, plan.runtime_plan.configurations], [plan.cost, plan.configurations]
    assert Runtime::SyntaxRepairPlan.new(**fields)
    assert_rejected("requires one runtime plan", Runtime::SyntaxRepairPlan, fields,
                    runtime_plan: [nil, plan], edits: [nil, [nil], plan.runtime_plan.edits])
    assert_rejected("count must match", Runtime::SyntaxRepairPlan, fields, edits: [[], plan.edits * 2])
    assert_rejected("metadata must match", Runtime::SyntaxRepairPlan, fields, edits: others)
  end

  def test_a_result_rejects_each_field_of_a_wrong_type
    {
      "unknown syntax repair status" => { status: [:ok, nil] },
      "unknown syntax repair bounded status" => { bounded_status: [:accepted, nil] },
      "text_edits must contain only" => { text_edits: [nil, [nil]] },
      "diagnostics must be immutable" => { diagnostics: [nil, [nil]] },
      "syntax_root must be" => { syntax_root: [nil] },
      "reason must be a Symbol" => { reason: ["text"] },
      "plan must be a SyntaxRepairPlan" => { plan: [repair("+").plan.runtime_plan] },
      "updated_source must be" => { updated_source: ["1 +2"] },
      "validation must be" => { validation: [true] }
    }.each { |message, changes| assert_rejected(message, Runtime::SyntaxRepairResult, fields_of(repair("+")), changes) }
  end

  def test_a_completed_result_requires_a_plan_edits_and_a_validation_that_agrees
    accepted, progress, rejected = ["+", "+ +", "@"].map { |text| fields_of(repair(text)) }

    assert_equal(%i[accepted progress rejected], [accepted, progress, rejected].map { |fields| fields[:status] })
    [accepted, progress, rejected].each do |fields|
      assert Runtime::SyntaxRepairResult.new(**fields)
      {
        "must be selected" => { bounded_status: %i[exhausted not_found] }, "requires a plan" => { plan: [nil] },
        "requires text edits" => { text_edits: [[]] }, "cannot have a reason" => { reason: [:other] },
        "requires updated source and validation" => { updated_source: [nil], validation: [nil] }
      }.each { |message, changes| assert_rejected(message, Runtime::SyntaxRepairResult, fields, changes) }
    end
    assert_rejected("must succeed", Runtime::SyntaxRepairResult, accepted, validation: [progress[:validation]])
    assert_rejected("must report an error", Runtime::SyntaxRepairResult, accepted, status: %i[progress rejected])
  end

  def test_a_result_without_a_repair_exposes_no_edits_and_no_validation
    accepted = fields_of(repair("+"))
    empty = accepted.merge(plan: nil, text_edits: [], updated_source: nil, validation: nil, reason: :other)
    unavailable = empty.merge(status: :unavailable)
    bounded = %i[exhausted not_found].map { |status| empty.merge(status: status, bounded_status: status) }

    [unavailable, *bounded].each do |fields|
      assert Runtime::SyntaxRepairResult.new(**fields)
      assert_rejected("cannot expose text edits", Runtime::SyntaxRepairResult, fields,
                      text_edits: [accepted[:text_edits]])
      assert_rejected("cannot expose validation", Runtime::SyntaxRepairResult, fields,
                      accepted.slice(:updated_source, :validation).transform_values { |value| [value] })
    end
    assert_rejected("must be selected", Runtime::SyntaxRepairResult, unavailable, bounded_status: [:exhausted])
    assert_rejected("requires a reason", Runtime::SyntaxRepairResult, unavailable, reason: [nil])
    assert_rejected("does not match", Runtime::SyntaxRepairResult, bounded.first,
                    bounded_status: %i[selected not_found])
  end

  def test_a_repair_checks_the_token_text_and_the_policy
    session = parser_class.syntax_session("1 2", execution_profile: :trusted_application_code)
    [nil, [["PLUS", "+"]], { PLUS: "+" }, { "PLUS" => :+ }, { "PLUS" => "" }, { "PLUS" => nil }].each do |text|
      error = assert_raises(ArgumentError, text.inspect) { session.repair(token_text: text) }
      assert_match(/token_text must map/, error.message)
    end
    assert_match(/policy must be/, assert_raises(ArgumentError) { session.repair(policy: {}) }.message)
  end

  def test_a_repair_may_reach_each_limit_but_not_exceed_it
    { max_source_bytes: [:source_bytes, 4], max_inserted_bytes: [:inserted_bytes, 1],
      max_edits_per_operation: [:edits_per_operation, 2, "2 + + + 3"] }.each do |name, (resource, limit, source)|
      assert_equal :accepted, limited_repair(name, limit, source || "1 2").status, name
      error = assert_raises(Runtime::SyntaxSessionResourceLimitError, name.to_s) do
        limited_repair(name, limit - 1, source || "1 2")
      end
      assert_equal [resource, limit - 1, limit], [error.resource, error.limit, error.observed]
    end
  end

  private

  def limited_repair(name, limit, source)
    limits = Runtime::SyntaxSessionLimits.new(name => limit)
    parser_class.syntax_session(source, execution_profile: :trusted_application_code, limits: limits)
                .repair(token_text: { "PLUS" => "+" })
  end

  def assert_rejected(message, type, fields, changes)
    changes.each do |name, values|
      values.each do |value|
        error = assert_raises(ArgumentError, "#{name}: #{value.inspect}") { type.new(**fields, name => value) }
        assert_includes error.message, message, "#{name}: #{value.inspect}"
      end
    end
  end

  def fields_of(result)
    %i[status bounded_status reason plan text_edits syntax_root diagnostics updated_source validation]
      .to_h { |name| [name, result.public_send(name)] }
  end

  def repair(text)
    parser_class.syntax_session("1 2",
                                execution_profile: :trusted_application_code).repair(token_text: { "PLUS" => text })
  end

  def parser_class
    @parser_class ||= begin
      grammar = Ibex::Normalizer.new(Ibex::Frontend::Parser.new(SOURCE, file: "repair_value.y").parse).normalize
      namespace = Module.new
      namespace.module_eval(Ibex::Codegen::Ruby.new(Ibex::LALR::Builder.new(grammar).build).generate, "repair_value.rb")
      namespace.const_get(:RepairValueParser)
    end
  end
end
