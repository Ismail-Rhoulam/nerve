%{
  configs: [
    %{
      name: "default",
      files: %{
        included: ["lib/", "test/", "config/"],
        excluded: [~r"/_build/", ~r"/deps/", ~r"/node_modules/"]
      },
      strict: true,
      checks: [
        # The CI gate should catch correctness and safety issues. These style-only
        # checks are noisy in the existing codebase and would block unrelated work.
        {Credo.Check.Consistency.LineEndings, false},
        {Credo.Check.Design.AliasUsage, false},
        {Credo.Check.Readability.AliasOrder, false},
        {Credo.Check.Readability.Semicolons, false},
        {Credo.Check.Readability.WithSingleClause, false},
        {Credo.Check.Refactor.CyclomaticComplexity, false},
        {Credo.Check.Refactor.MapJoin, false},
        {Credo.Check.Refactor.Nesting, false},
        {Credo.Check.Refactor.RedundantWithClauseResult, false}
      ]
    }
  ]
}
