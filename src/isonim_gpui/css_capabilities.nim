## What the GPUI renderer shows of CSS: the values that change what is drawn,
## and change it to what they say.
##
## Each entry names a property, the values of it that are shown, written as a
## CSS value definition, and the units, hex colour lengths and single
## percentages among them that are read. isonim's `showsCssValue`
## (`isonim/css/values/capabilities`) says whether a value is within the list.
## A plain tuple, so that this module needs no isonim.
##
## A default that is drawn when nothing is said (`width: auto`) is listed too.
## Not listed: a value drawn as another one (`green`, `row-reverse`), and
## `box-shadow`, which the render plan carries and the window does not draw.
## `top`, `right`, `bottom` and `left` apply to an absolutely positioned
## element, as the list cannot say. A `background-image` is painted on a round
## element alone, and a `mask-image`, the path of a local SVG file, cuts the
## background colour and not what is in front of it. The name of a generic font
## (`monospace`) is not listed, because GPUI looks for a font of that name.
## `tests/test_renderer_css_capabilities.nim` checks the list against the style
## the shim gives GPUI.

const
  turn = "<percentage [0,100]>"
  colors = "<hex-color> | red | blue | white | black | gray | grey"
  numerics = "normal | [ [ lining-nums | oldstyle-nums ] || " &
    "[ proportional-nums | tabular-nums ] || " &
    "[ diagonal-fractions | stacked-fractions ] || ordinal || slashed-zero ]"

func pixels(properties: openArray[string];
    syntax: string): seq[tuple[property, syntax, forms: string]] =
  for property in properties: result.add (property, syntax, "px")

const gpuiCssCapabilities*: seq[tuple[property, syntax, forms: string]] =
  pixels(["padding", "padding-top", "padding-right", "padding-bottom",
    "padding-left", "border-width", "border-top-width",
    "border-right-width", "border-bottom-width", "border-left-width",
    "border-radius", "border-top-left-radius", "border-top-right-radius",
    "border-bottom-right-radius", "border-bottom-left-radius", "font-size"],
    "<length [0,∞]>") &
  pixels(["min-width", "min-height", "flex-basis"], "auto | <length [0,∞]>") &
  pixels(["max-width", "max-height"], "none | <length [0,∞]>") &
  pixels(["margin", "margin-top", "margin-right", "margin-bottom",
    "margin-left", "top", "right", "bottom", "left"], "<length>") & @[
  ("gap", "normal | <length [0,∞]>", "px"),
  ("width", "auto | <length-percentage [0,∞]>", "px 100%"),
  ("height", "auto | <length-percentage [0,∞]>", "px 100%"),
  ("background-color", colors & " | transparent", "#6 #8"),
  ("background", "none | " & colors & " | transparent", "#6 #8"),
  ("color", colors, "#6 #8"),
  ("border-color", colors, "#6 #8"),
  ("border-style", "solid | dashed", ""),
  # A pie: the second colour starts where the first ends, which the syntax
  # cannot say.
  ("background-image", "none | conic-gradient( [ " & colors & " ] " &
    "[ <number [0,0]> | <percentage [0,0]> ] " & turn & ", [ " & colors & " ] " &
    turn & " <percentage [100,100]> )", "#6 #8"),
  ("mask-image", "none | <url>", ""),
  ("display", "block | flex", ""),
  ("flex-direction", "row | column", ""),
  ("flex-grow", "<number [0,∞]>", ""),
  ("flex-shrink", "<number [0,∞]>", ""),
  ("align-items", "normal | stretch | center | start | end | flex-start | flex-end", ""),
  ("justify-content", "normal | center | start | end | flex-start | flex-end | " &
    "space-between | space-around", ""),
  ("position", "static | absolute", ""),
  ("overflow", "visible | hidden", ""),
  ("opacity", "<number [0,1]>", ""),
  ("cursor", "auto | default | pointer | text | col-resize | row-resize | grab | " &
    "grabbing | not-allowed", ""),
  ("white-space", "normal | nowrap", ""),
  ("text-overflow", "clip | ellipsis", ""),
  ("font-family", "<font-family-name>", ""),
  ("font-weight", "normal | bold | <number [1,1000]>", ""),
  ("font-style", "normal | italic | oblique", ""),
  ("font-variant-numeric", numerics, ""),
  ("line-height", "<length [0.01px,∞]> | <number [0.01,∞]>", "px"),
  ("letter-spacing", "normal | <length>", "px em"),
  ("text-align", "left | start | center | right | end", ""),
  ("text-decoration", "none | underline || line-through", "")]
