locals = [data: 2, data: 3, act: 3, act: 4, state: 2, state: 3, run: 2, run: 3, part: 3]

[
  inputs: ["{mix,.formatter}.exs", "{config,lib,test}/**/*.{ex,exs}"],
  locals_without_parens: locals,
  export: [locals_without_parens: locals]
]
