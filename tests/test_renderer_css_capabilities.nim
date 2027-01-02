## What the GPUI renderer says it shows of CSS is what it draws.
##
## Each sample goes through `setStyle`, as a component's styles do. What is
## drawn is read from the shim (`drawnStyle`): the style GPUI gets, and what
## the shim paints itself. It is compared with the same element without the
## sample. Not the pixels: GPUI draws none on a Linux host without a display.
##
## Needs the shim built with `--features gpui-headless` or `gpui-backend`.

import std/[strutils, unittest]
import isonim/css/values/capabilities
import isonim_gpui/css_capabilities
import isonim_gpui/renderer

const
  same = "same"
    ## It is shown, and it is what is drawn when nothing is said.
  dropped = "dropped"
    ## Nothing changes.
  wrong = "wrong"
    ## Something else is drawn than CSS says.

func pixelSamples(property: string): seq[(string, string, string)] =
  ## Of a property that takes one length in pixels, with its place in the style.
  let parts = property.split('-')
  let drawn = case property
    of "top", "right", "bottom", "left": "inset: EdgesRefinement {" & property & ": Some(3px"
    of "min-width", "max-width", "min-height", "max-height":
      parts[0] & "_size: SizeRefinement {" & parts[1] & ": Some(3px"
    of "gap": "gap: SizeRefinement {width: Some(3px,),height: Some(3px"
    of "flex-basis": "flex_basis: Some(3px"
    of "font-size": "font_size: Some(3px"
    of "width", "height": "size: SizeRefinement {" & property & ": Some(3px"
    of "border-radius": "corner_radii: CornersRefinement {top_left: Some(3px"
    elif property.endsWith("-radius"):
      "corner_radii: CornersRefinement {" & parts[1] & "_" & parts[2] & ": Some(3px"
    elif property.startsWith("border-"):
      "border_widths: EdgesRefinement {" & (if parts.len == 3: parts[1] else: "top") & ": Some(3px"
    else: parts[0] & ": EdgesRefinement {" & (if parts.len == 2: parts[1] else: "top") & ": Some(3px"
  @[(property, "3px", drawn), (property, "2em", dropped),
    (property, "calc(1px + 2px)", dropped)]

proc allSamples(): seq[(string, string, string)] =
  for property in ["padding", "padding-top", "padding-right", "padding-bottom",
      "padding-left", "margin", "margin-top", "margin-right", "margin-bottom",
      "margin-left", "top", "right", "bottom", "left", "gap", "flex-basis",
      "border-width", "border-top-width", "border-right-width",
      "border-bottom-width", "border-left-width", "border-radius",
      "border-top-left-radius", "border-top-right-radius",
      "border-bottom-right-radius", "border-bottom-left-radius", "min-width",
      "min-height", "max-width", "max-height", "width", "height", "font-size"]:
    result.add pixelSamples(property)
  for (property, field) in [("color", "text: TextStyleRefinement {color: Some("), ("border-color", "border_color: Some("),
      ("background-color", "background: Some(Color(Solid("),
      ("background", "background: Some(Color(Solid(")]:
    for (value, drawn) in [("#ff0000", "Hsla {h: 0.0,s: 1.0,l: 0.5,a: 1.0"),
        ("#ff000080", "Hsla {h: 0.0,s: 1.0,l: 0.5,a: 0.5"),
        ("red", "Hsla {h: 0.0,s: 1.0,l: 0.5,a: 1.0"),
        ("blue", "Hsla {h: 0.6666667,s: 1.0,l: 0.5,a: 1.0"),
        ("white", "Hsla {h: 0.0,s: 0.0,l: 1.0,a: 1.0"),
        ("black", "Hsla {h: 0.0,s: 0.0,l: 0.0,a: 1.0"),
        ("gray", "Hsla {h: 0.0,s: 0.0,l: 0.50"), ("grey", "Hsla {h: 0.0,s: 0.0,l: 0.50")]:
      result.add (property, value, field & drawn)
    for value in ["#f00", "rgb(1, 2, 3)", "teal"]: result.add (property, value, dropped)
    result.add (property, "green", wrong)
    result.add (property, "transparent", if field.startsWith("background"): same else: dropped)
  for (property, value, drawn) in [
      ("width", "100%", "size: SizeRefinement {width: Some(100%"), ("width", "50%", dropped),
      ("height", "100%", "size: SizeRefinement {height: Some(100%"), ("height", "50%", dropped),
      ("width", "auto", same), ("height", "auto", same), ("min-width", "auto", same),
      ("min-height", "auto", same), ("max-width", "none", same), ("max-height", "none", same),
      ("flex-basis", "auto", same), ("gap", "normal", same), ("margin", "-3px", "top: Some(-3px"),
      ("padding", "3px 4px", dropped), ("margin", "auto", dropped), ("gap", "3px 4px", dropped),
      ("border-style", "solid", same), ("border-style", "dashed", "border_style: Some(Dashed"),
      ("border-style", "dotted", dropped), ("border-width", "thin", dropped),
      ("border-width", "1.5px", "top: Some(1.5px"), ("border", "1px solid red", dropped),
      ("background-image", "conic-gradient(red 0 25%, #0000ff 25% 100%)", "0.25"),
      ("background-image", "conic-gradient(red 10% 25%, blue 25% 100%)", dropped),
      ("background-image", "conic-gradient(red 0 25%, blue 25% 90%)", dropped),
      ("background", "none", same), ("background", "RED", dropped),
      ("background-image", "none", same), ("background-image", "linear-gradient(red, blue)", dropped),
      ("mask-image", "url(a.svg)", "mask_image: Some(\"a.svg\""), ("mask-image", "none", same),
      ("display", "flex", "display: Some(Flex"), ("display", "block", same),
      ("display", "none", dropped), ("display", "grid", dropped),
      ("flex-direction", "row", "flex_direction: Some(Row"),
      ("flex-direction", "column", "flex_direction: Some(Column"),
      ("flex-direction", "row-reverse", wrong), ("flex-direction", "column-reverse", wrong),
      ("flex-wrap", "wrap", dropped), ("flex-grow", "2", "flex_grow: Some(2.0"),
      ("flex-shrink", "3", "flex_shrink: Some(3.0"),
      ("align-items", "center", "align_items: Some(Center"),
      ("align-items", "start", "align_items: Some(FlexStart"),
      ("align-items", "flex-start", "align_items: Some(FlexStart"),
      ("align-items", "end", "align_items: Some(FlexEnd"),
      ("align-items", "flex-end", "align_items: Some(FlexEnd"),
      ("align-items", "normal", same), ("align-items", "stretch", same),
      ("align-items", "baseline", dropped),
      ("justify-content", "center", "justify_content: Some(Center"),
      ("justify-content", "start", "justify_content: Some(Start"),
      ("justify-content", "flex-start", "justify_content: Some(Start"),
      ("justify-content", "end", "justify_content: Some(End"),
      ("justify-content", "flex-end", "justify_content: Some(End"),
      ("justify-content", "space-between", "justify_content: Some(SpaceBetween"),
      ("justify-content", "space-around", "justify_content: Some(SpaceAround"),
      ("justify-content", "normal", same), ("justify-content", "space-evenly", dropped),
      ("position", "absolute", "position: Some(Absolute"), ("position", "static", same),
      ("position", "fixed", dropped),
      ("overflow", "hidden", "overflow: PointRefinement {x: Some(Hidden"),
      ("overflow", "visible", same), ("overflow", "auto", dropped),
      ("opacity", "0.5", "opacity: Some(0.5"), ("opacity", "50%", dropped),
      ("box-shadow", "0 2px 4px red", dropped), ("visibility", "hidden", dropped),
      ("cursor", "auto", same), ("cursor", "default", "mouse_cursor: Some(Arrow"),
      ("cursor", "pointer", "mouse_cursor: Some(PointingHand"),
      ("cursor", "text", "mouse_cursor: Some(IBeam"),
      ("cursor", "col-resize", "mouse_cursor: Some(ResizeColumn"),
      ("cursor", "row-resize", "mouse_cursor: Some(ResizeRow"),
      ("cursor", "grab", "mouse_cursor: Some(OpenHand"),
      ("cursor", "grabbing", "mouse_cursor: Some(ClosedHand"),
      ("cursor", "not-allowed", "mouse_cursor: Some(OperationNotAllowed"),
      ("cursor", "crosshair", dropped),
      ("white-space", "normal", "white_space: Some(Normal"),
      ("white-space", "nowrap", "white_space: Some(Nowrap"), ("white-space", "pre", wrong),
      ("white-space", "pre-wrap", dropped),
      ("text-overflow", "ellipsis", "text_overflow: Some(Truncate("),
      ("text-overflow", "clip", same),
      ("font-family", "Inter", "font_family: Some(\"Inter\""),
      ("font-family", "\"Open Sans\"", "font_family: Some(\"Open Sans\""),
      ("font-family", "Inter, serif", wrong), ("font-family", "monospace", wrong),
      ("font-weight", "bold", "FontWeight(700.0"), ("font-weight", "normal", "FontWeight(400.0"),
      ("font-weight", "450", "FontWeight(450.0"), ("font-weight", "lighter", wrong),
      ("font-style", "italic", "font_style: Some(Italic"),
      ("font-style", "normal", "font_style: Some(Normal"),
      ("font-style", "oblique", "font_style: Some(Oblique"), ("font-style", "oblique 10deg", wrong),
      ("font-variant-numeric", "normal", "font_features: Some(FontFeatures"),
      ("font-variant-numeric", "lining-nums tabular-nums", "lnum: 1,tnum: 1"),
      ("font-variant-numeric", "oldstyle-nums proportional-nums", "onum: 1,pnum: 1"),
      ("font-variant-numeric", "diagonal-fractions ordinal", "frac: 1,ordn: 1"),
      ("font-variant-numeric", "stacked-fractions slashed-zero", "afrc: 1,zero: 1"),
      ("line-height", "22px", "line_height: Some(22px"), ("line-height", "1.5", "line_height: Some(150%"),
      ("line-height", "0", dropped), ("line-height", "0px", dropped),
      ("line-height", "normal", dropped), ("line-height", "150%", dropped),
      ("letter-spacing", "2px", "letter_spacing: Some(Px(2.0"),
      ("letter-spacing", "0.1em", "letter_spacing: Some(Em(0.1"),
      ("letter-spacing", "normal", "letter_spacing: Some(Px(0.0"), ("letter-spacing", "1rem", dropped),
      ("text-align", "left", "text_align: Some(Left"), ("text-align", "start", "text_align: Some(Left"),
      ("text-align", "center", "text_align: Some(Center"),
      ("text-align", "right", "text_align: Some(Right"), ("text-align", "end", "text_align: Some(Right"),
      ("text-align", "justify", dropped),
      ("text-decoration", "underline", "underline: Some("),
      ("text-decoration", "line-through", "strikethrough: Some("),
      ("text-decoration", "underline line-through", "strikethrough: Some("),
      ("text-decoration", "none", same), ("text-decoration", "overline", dropped),
      ("text-decoration", "underline wavy", wrong), ("text-transform", "uppercase", dropped)]:
    result.add (property, value, drawn)

let
  samples = allSamples()
  r = GpuiRenderer()

proc drawn(property, value: string): string =
  ## Without white space. An inset applies to an absolutely positioned element.
  let element = r.createElement("div")
  if property in ["top", "right", "bottom", "left"]:
    r.setStyle(element, "position", "absolute")
  if value.len > 0: r.setStyle(element, property, value)
  r.drawnStyle(element).multiReplace((" ", ""), ("\n", ""))

suite "What the GPUI renderer shows of CSS":
  test "what is drawn is what the list says":
    for (property, value, effect) in samples:
      checkpoint property & ": " & value
      check gpuiCssCapabilities.showsCssValue(property, value) == (effect notin [dropped, wrong])
      let plain = drawn(property, "")
      let styled = drawn(property, value)
      require plain.len > 0
      if effect in [same, dropped]: check styled == plain
      else:
        check styled != plain
        if effect != wrong:
          check effect.replace(" ", "") in styled
          check effect.replace(" ", "") notin plain

  test "the list can be read":
    check cssCapabilityProblems(gpuiCssCapabilities).len == 0

  test "every property and keyword of the list has a sample":
    for entry in gpuiCssCapabilities:
      var words: seq[string]
      for word in entry.syntax.split({' ', '[', ']', '|', '(', ')', ',', '{', '}'}):
        if word.len > 0 and word[0] in Letters and "<" & word & ">" notin entry.syntax:
          words.add word
      for (property, value, effect) in samples:
        if property == entry.property and effect notin [dropped, wrong]:
          for i in countdown(words.high, 0):
            if words[i] in value: words.delete i
      checkpoint entry.property & ": " & words.join(" ")
      if entry.property == "background-image":
        # Its colours are those of `background-color`.
        check "conic-gradient" notin words and "none" notin words
      else: check words.len == 0
      var sampled = false
      for sample in samples:
        if sample[0] == entry.property and sample[2] notin [dropped, wrong]: sampled = true
      check sampled
