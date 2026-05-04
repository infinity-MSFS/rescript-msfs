@inline
let normalize = (unit: string): string =>
  switch unit {
  | "bool" | "Bool" | "boolean" | "Boolean" => "bool"
  | "number" | "Number" => "number"
  | "Degrees" | "degrees" | "degree" => "degree"
  | "Percent" | "percent" => "percent"
  | "Feet" | "feet" | "feets" | "Feets" => "feet"
  | "Knots" | "knots" => "knots"
  | "Hz" | "hz" | "Hertz" | "hertz" => "Hz"
  | "Radians" | "radians" | "radian" => "radian"
  | "Seconds" | "seconds" | "second" => "second"
  | "Pounds" | "pounds" | "pound" | "lbs" => "pounds"
  | "Gallons" | "gallons" | "gallon" => "gallons"
  | "celsius" | "Celsius" | "C" => "celsius"
  | other => other
  }

// Canonical pre-normalized constants. Use these in hot code paths to skip
// normalization entirely.
module Canonical = {
  let bool = "bool"
  let number = "number"
  let degree = "degree"
  let percent = "percent"
  let feet = "feet"
  let knots = "knots"
  let hz = "Hz"
  let radian = "radian"
  let second = "second"
  let pounds = "pounds"
  let gallons = "gallons"
  let celsius = "celsius"
  let xyz = "xyz" // for game vars like camera position
  let string = "string"
}

// Var type tag. Matches the original code's varType field for compatibility,
// but we use a polymorphic variant with @as for zero-cost integer at runtime.
type varType =
  | @as(0) SimVar
  | @as(1) GlobalVar
  | @as(2) GameVar
