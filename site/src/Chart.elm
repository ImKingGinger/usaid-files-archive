module Chart exposing
    ( Point
    , Series
    , heat
    , line
    , meter
    , scatter
    , spark
    , sparkBars
    , stacked
    )

{-| Hand-written SVG charts. Every mark that stands for documents navigates
(via `go href`) to those documents. Tooltips are SVG <title>s.
-}

import Dict exposing (Dict)
import Html exposing (Html, div)
import Html.Attributes as HA
import Svg exposing (Svg)
import Svg.Attributes as SA
import Svg.Events as SE


f : Float -> String
f x =
    String.fromFloat (toFloat (round (x * 10)) / 10)


type alias Series =
    { key : String, label : String, color : String, values : Dict String Float }


niceMax : Float -> Float
niceMax m =
    if m <= 0 then
        1

    else
        let
            p =
                10 ^ toFloat (floor (logBase 10 m))

            r =
                m / p
        in
        (if r <= 1 then
            1

         else if r <= 2 then
            2

         else if r <= 2.5 then
            2.5

         else if r <= 5 then
            5

         else
            10
        )
            * p


{-| Stacked columns over ordered x categories (months, years…).
`href series x` is where a segment goes; series "" means the whole column.
`padL`/`padR` set the plot's left and right edges (so a chart can line up
with another drawing); `band` shades the x range (from, to), inclusive.
-}
stacked :
    { w : Float
    , h : Float
    , padL : Float
    , padR : Float
    , band : Maybe ( String, String )
    , xs : List String
    , tick : String -> Maybe String
    , series : List Series
    , href : String -> String -> String
    , fmt : Float -> String
    , xTitle : String -> String
    , go : String -> msg
    }
    -> Html msg
stacked cfg =
    let
        padL =
            cfg.padL

        padB =
            15

        padT =
            6

        plotW =
            cfg.w - padL - cfg.padR

        plotH =
            cfg.h - padB - padT

        n =
            Basics.max 1 (List.length cfg.xs)

        bw =
            plotW / toFloat n

        total x =
            List.sum (List.map (\s -> Dict.get x s.values |> Maybe.withDefault 0) cfg.series)

        top =
            niceMax (cfg.xs |> List.map total |> List.maximum |> Maybe.withDefault 1)

        yOf v =
            padT + plotH - v / top * plotH

        gap =
            if bw > 5 then
                1

            else
                0.4

        column i x =
            let
                x0 =
                    padL + toFloat i * bw

                tot =
                    total x

                segs =
                    cfg.series
                        |> List.foldl
                            (\s ( acc, base ) ->
                                let
                                    v =
                                        Dict.get x s.values |> Maybe.withDefault 0
                                in
                                if v <= 0 then
                                    ( acc, base )

                                else
                                    let
                                        y1 =
                                            yOf (base + v)

                                        y0 =
                                            yOf base

                                        hh =
                                            Basics.max 0.8 (y0 - y1 - 0.6)
                                    in
                                    ( Svg.rect
                                        [ SA.x (f (x0 + gap / 2))
                                        , SA.y (f y1)
                                        , SA.width (f (Basics.max 0.6 (bw - gap)))
                                        , SA.height (f hh)
                                        , SA.fill s.color
                                        , SA.class "sgm"
                                        , SE.onClick (cfg.go (cfg.href s.key x))
                                        ]
                                        [ Svg.title [] [ Svg.text (cfg.xTitle x ++ " · " ++ s.label ++ ": " ++ cfg.fmt v ++ "  (total " ++ cfg.fmt tot ++ ")") ] ]
                                        :: acc
                                    , base + v
                                    )
                            )
                            ( [], 0 )
                        |> Tuple.first
            in
            Svg.g [ SA.class "col" ]
                (Svg.rect
                    [ SA.x (f x0)
                    , SA.y (f padT)
                    , SA.width (f bw)
                    , SA.height (f plotH)
                    , SA.class "hit"
                    , SE.onClick (cfg.go (cfg.href "" x))
                    ]
                    [ Svg.title [] [ Svg.text (cfg.xTitle x ++ ": " ++ cfg.fmt tot) ] ]
                    :: segs
                )

        -- wide columns (years) get a centred label; narrow ones (months) a
        -- tick at the column's left edge with the label just after it
        ticks =
            cfg.xs
                |> List.indexedMap
                    (\i x ->
                        case cfg.tick x of
                            Just lbl ->
                                if bw >= 22 then
                                    [ Svg.text_ [ SA.x (f (padL + toFloat i * bw + bw / 2)), SA.y (f (cfg.h - 3)), SA.textAnchor "middle", SA.class "axl" ] [ Svg.text lbl ] ]

                                else
                                    [ Svg.line [ SA.x1 (f (padL + toFloat i * bw)), SA.x2 (f (padL + toFloat i * bw)), SA.y1 (f padT), SA.y2 (f (padT + plotH + 4)), SA.class "tick yr" ] []
                                    , Svg.text_ [ SA.x (f (padL + toFloat i * bw + 2)), SA.y (f (cfg.h - 3)), SA.class "axl" ] [ Svg.text lbl ]
                                    ]

                            Nothing ->
                                []
                    )
                |> List.concat

        bandSvg =
            case cfg.band of
                Just ( b0, b1 ) ->
                    let
                        inBand =
                            cfg.xs |> List.indexedMap Tuple.pair |> List.filter (\( _, x ) -> x >= b0 && x <= b1) |> List.map Tuple.first
                    in
                    case ( List.minimum inBand, List.maximum inBand ) of
                        ( Just i0, Just i1 ) ->
                            [ Svg.rect [ SA.x (f (padL + toFloat i0 * bw)), SA.y (f padT), SA.width (f (toFloat (i1 - i0 + 1) * bw)), SA.height (f plotH), SA.class "xband" ] [] ]

                        _ ->
                            []

                Nothing ->
                    []

        -- skip the half-way gridline when it would print the same label as
        -- the top one (counts of 1: "1, 1")
        grid =
            (if cfg.fmt (top * 0.5) == cfg.fmt top || cfg.fmt (top * 0.5) == cfg.fmt 0 || (top <= 50 && toFloat (round (top * 0.5)) /= top * 0.5) then
                [ 1 ]

             else
                [ 0.5, 1 ]
            )
                |> List.concatMap
                    (\fr ->
                        [ Svg.line [ SA.x1 (f padL), SA.x2 (f (cfg.w - cfg.padR)), SA.y1 (f (yOf (top * fr))), SA.y2 (f (yOf (top * fr))), SA.class "gridln" ] []
                        , Svg.text_ [ SA.x (f (padL - 4)), SA.y (f (yOf (top * fr) + 3)), SA.textAnchor "end", SA.class "axl" ] [ Svg.text (cfg.fmt (top * fr)) ]
                        ]
                    )
    in
    Svg.svg [ SA.viewBox ("0 0 " ++ f cfg.w ++ " " ++ f cfg.h), SA.class "chart", fontScale cfg.w ]
        (bandSvg
            ++ grid
            ++ [ Svg.line [ SA.x1 (f padL), SA.x2 (f (cfg.w - cfg.padR)), SA.y1 (f (padT + plotH)), SA.y2 (f (padT + plotH)), SA.class "axis" ] [] ]
            ++ ticks
            ++ List.indexedMap column cfg.xs
        )


type alias Point =
    { x : String, y : Float }


{-| Line chart, shared y axis from 0. Points carry tooltips; clicking a point
goes to `href series x` when that's not "".
-}
line :
    { w : Float
    , h : Float
    , xs : List String
    , series : List Series
    , fmt : Float -> String
    , href : String -> String -> String
    , go : String -> msg
    }
    -> Html msg
line cfg =
    let
        padL =
            46

        padB =
            15

        padT =
            8

        plotW =
            cfg.w - padL - 10

        plotH =
            cfg.h - padB - padT

        n =
            List.length cfg.xs

        xOf i =
            if n <= 1 then
                padL + plotW / 2

            else
                padL + toFloat i / toFloat (n - 1) * plotW

        top =
            niceMax (cfg.series |> List.concatMap (.values >> Dict.values) |> List.maximum |> Maybe.withDefault 1)

        yOf v =
            padT + plotH - v / top * plotH

        seriesSvg s =
            let
                pts =
                    cfg.xs |> List.indexedMap (\i x -> Dict.get x s.values |> Maybe.map (\v -> ( i, x, v ))) |> List.filterMap identity
            in
            Svg.g []
                (Svg.polyline [ SA.points (String.join " " (List.map (\( i, _, v ) -> f (xOf i) ++ "," ++ f (yOf v)) pts)), SA.fill "none", SA.stroke s.color, SA.strokeWidth "2", SA.class "ln" ] []
                    :: List.map
                        (\( i, x, v ) ->
                            let
                                h =
                                    cfg.href s.key x
                            in
                            Svg.circle
                                ([ SA.cx (f (xOf i)), SA.cy (f (yOf v)), SA.r "3.5", SA.fill s.color, SA.class "pt" ]
                                    ++ (if h /= "" then
                                            [ SE.onClick (cfg.go h) ]

                                        else
                                            []
                                       )
                                )
                                [ Svg.title [] [ Svg.text (s.label ++ " · " ++ x ++ ": " ++ cfg.fmt v) ] ]
                        )
                        pts
                )

        grid =
            [ 0, 0.5, 1 ]
                |> List.concatMap
                    (\fr ->
                        [ Svg.line [ SA.x1 (f padL), SA.x2 (f (cfg.w - 6)), SA.y1 (f (yOf (top * fr))), SA.y2 (f (yOf (top * fr))), SA.class "gridln" ] []
                        , Svg.text_ [ SA.x (f (padL - 5)), SA.y (f (yOf (top * fr) + 3)), SA.textAnchor "end", SA.class "axl" ] [ Svg.text (cfg.fmt (top * fr)) ]
                        ]
                    )

        xlabels =
            cfg.xs
                |> List.indexedMap
                    (\i x ->
                        if n <= 12 || modBy (n // 8 + 1) i == 0 then
                            Svg.text_ [ SA.x (f (xOf i)), SA.y (f (cfg.h - 3)), SA.textAnchor "middle", SA.class "axl" ] [ Svg.text x ]

                        else
                            Svg.text ""
                    )
    in
    Svg.svg [ SA.viewBox ("0 0 " ++ f cfg.w ++ " " ++ f cfg.h), SA.class "chart", fontScale cfg.w ]
        (grid ++ xlabels ++ List.map seriesSvg cfg.series)


{-| Tiny trend line. Values in order; draws the last point as a dot.
-}
spark : Float -> Float -> List Float -> Html msg
spark w h vals =
    let
        n =
            List.length vals

        top =
            Basics.max 1 (List.maximum vals |> Maybe.withDefault 1)

        xOf i =
            if n <= 1 then
                0

            else
                toFloat i / toFloat (n - 1) * (w - 3) + 1

        yOf v =
            h - 1.5 - v / top * (h - 3)

        pts =
            List.indexedMap (\i v -> f (xOf i) ++ "," ++ f (yOf v)) vals

        lastDot =
            case List.reverse vals of
                v :: _ ->
                    [ Svg.circle [ SA.cx (f (xOf (n - 1))), SA.cy (f (yOf v)), SA.r "1.6", SA.class "sp-dot" ] [] ]

                [] ->
                    []
    in
    Svg.svg [ SA.viewBox ("0 0 " ++ f w ++ " " ++ f h), SA.width (f w), SA.height (f h), SA.class "spark" ]
        (Svg.line [ SA.x1 "0", SA.x2 (f w), SA.y1 (f (h - 0.5)), SA.y2 (f (h - 0.5)), SA.class "sp-base" ] []
            :: Svg.polyline [ SA.points (String.join " " pts), SA.class "sp-line" ] []
            :: lastDot
        )


{-| Tiny column chart; each column can navigate.
-}
sparkBars : Float -> Float -> List ( String, Float, String ) -> (String -> msg) -> Html msg
sparkBars w h items go =
    let
        n =
            Basics.max 1 (List.length items)

        bw =
            w / toFloat n

        top =
            Basics.max 1 (items |> List.map (\( _, v, _ ) -> v) |> List.maximum |> Maybe.withDefault 1)
    in
    Svg.svg [ SA.viewBox ("0 0 " ++ f w ++ " " ++ f h), SA.width (f w), SA.height (f h), SA.class "spark sbars" ]
        (Svg.line [ SA.x1 "0", SA.x2 (f w), SA.y1 (f (h - 0.5)), SA.y2 (f (h - 0.5)), SA.class "sp-base" ] []
            :: List.indexedMap
                (\i ( lbl, v, href ) ->
                    let
                        bh =
                            if v <= 0 then
                                0

                            else
                                Basics.max 1.5 (v / top * (h - 1))
                    in
                    Svg.g
                        (if v > 0 && href /= "" then
                            [ SE.onClick (go href), SA.class "sb" ]

                         else
                            [ SA.class "sb" ]
                        )
                        [ Svg.title [] [ Svg.text (lbl ++ ": " ++ String.fromFloat v) ]
                        , Svg.rect [ SA.x (f (toFloat i * bw)), SA.y "0", SA.width (f bw), SA.height (f h), SA.fill "transparent" ] []
                        , Svg.rect [ SA.x (f (toFloat i * bw + 0.3)), SA.y (f (h - bh)), SA.width (f (Basics.max 0.6 (bw - 0.6))), SA.height (f bh), SA.class "sb-fill" ] []
                        ]
                )
                items
        )


{-| Inline magnitude bar for table cells.
-}
meter : Float -> Float -> Html msg
meter v top =
    div [ HA.class "meter" ]
        [ div [ HA.class "meter-fill", HA.style "width" (f (100 * v / Basics.max 1.0e-9 top) ++ "%") ] [] ]


{-| Sequential amber ramp: 0 = surface, 1 = full.
-}
heat : Float -> String
heat t =
    let
        c =
            clamp 0 1 t

        mix a b =
            String.fromInt (round (a + (b - a) * c))
    in
    "rgb(" ++ mix 28 255 ++ "," ++ mix 24 190 ++ "," ++ mix 18 60 ++ ")"


{-| Log-x scatter: points (label, x, y, color, href). x <= 0 points are
dropped by the caller.
-}
scatter :
    { w : Float
    , h : Float
    , xLabel : String
    , yLabel : String
    , fmtX : Float -> String
    , points : List { label : String, x : Float, y : Float, color : String, href : String, labelled : Bool }
    , go : String -> msg
    }
    -> Html msg
scatter cfg =
    let
        padL =
            34

        padB =
            26

        padT =
            18

        padR =
            10

        xs =
            List.map .x cfg.points |> List.filter (\x -> x > 0)

        lx0 =
            xs |> List.minimum |> Maybe.withDefault 1 |> logBase 10 |> floor |> toFloat

        lx1 =
            xs |> List.maximum |> Maybe.withDefault 10 |> logBase 10 |> ceiling |> toFloat |> Basics.max (lx0 + 1)

        ytop =
            niceMax (List.map .y cfg.points |> List.maximum |> Maybe.withDefault 1)

        xOf x =
            padL + (logBase 10 (Basics.max 1 x) - lx0) / (lx1 - lx0) * (cfg.w - padL - padR)

        yOf y =
            padT + (cfg.h - padT - padB) * (1 - y / ytop)

        decades =
            List.range (round lx0) (round lx1)

        grid =
            List.concatMap
                (\d ->
                    let
                        x =
                            xOf (10 ^ toFloat d)
                    in
                    [ Svg.line [ SA.x1 (f x), SA.x2 (f x), SA.y1 (f padT), SA.y2 (f (cfg.h - padB)), SA.class "gridln" ] []
                    , Svg.text_ [ SA.x (f x), SA.y (f (cfg.h - padB + 11)), SA.textAnchor "middle", SA.class "axl" ] [ Svg.text (cfg.fmtX (10 ^ toFloat d)) ]
                    ]
                )
                decades
                ++ List.concatMap
                    (\fr ->
                        [ Svg.line [ SA.x1 (f padL), SA.x2 (f (cfg.w - padR)), SA.y1 (f (yOf (ytop * fr))), SA.y2 (f (yOf (ytop * fr))), SA.class "gridln" ] []
                        , Svg.text_ [ SA.x (f (padL - 4)), SA.y (f (yOf (ytop * fr) + 3)), SA.textAnchor "end", SA.class "axl" ] [ Svg.text (String.fromFloat (ytop * fr)) ]
                        ]
                    )
                    [ 0, 0.5, 1 ]

        -- labels that would collide with one already placed are dropped
        -- (the point keeps its hover title)
        placed =
            cfg.points
                |> List.filter (\p -> p.x > 0 && p.labelled)
                |> List.foldl
                    (\p acc ->
                        let
                            px =
                                xOf p.x

                            py =
                                yOf p.y

                            wLab =
                                toFloat (String.length p.label) * 5.6 + 8
                        in
                        if List.any (\( _, ax, ay ) -> abs (ay - py) < 11 && abs (ax - px) < wLab + 20) acc then
                            acc

                        else
                            ( p.label, px, py ) :: acc
                    )
                    []
                |> List.map (\( l, _, _ ) -> l)

        pts =
            cfg.points
                |> List.filter (\p -> p.x > 0)
                |> List.map
                    (\p ->
                        Svg.g [ SE.onClick (cfg.go p.href), SA.class "spt" ]
                            [ Svg.title [] [ Svg.text (p.label ++ " · " ++ cfg.xLabel ++ " " ++ cfg.fmtX p.x ++ " · " ++ cfg.yLabel ++ " " ++ String.fromFloat p.y) ]
                            , Svg.rect [ SA.x (f (xOf p.x - 4)), SA.y (f (yOf p.y - 4)), SA.width "8", SA.height "8", SA.fill p.color ] []
                            , if p.labelled && List.member p.label placed then
                                if xOf p.x > cfg.w * 0.62 then
                                    Svg.text_ [ SA.x (f (xOf p.x - 6)), SA.y (f (yOf p.y + 3)), SA.textAnchor "end", SA.class "plbl" ] [ Svg.text p.label ]

                                else
                                    Svg.text_ [ SA.x (f (xOf p.x + 6)), SA.y (f (yOf p.y + 3)), SA.class "plbl" ] [ Svg.text p.label ]

                              else
                                Svg.text ""
                            ]
                    )
    in
    Svg.svg [ SA.viewBox ("0 0 " ++ f cfg.w ++ " " ++ f cfg.h), SA.class "chart", fontScale cfg.w ]
        (grid
            ++ [ Svg.text_ [ SA.x (f (cfg.w - padR)), SA.y (f (cfg.h - 2)), SA.textAnchor "end", SA.class "axt" ] [ Svg.text (cfg.xLabel ++ " (log) →") ]
               , Svg.text_ [ SA.x "2", SA.y "9", SA.class "axt" ] [ Svg.text ("↑ " ++ cfg.yLabel) ]
               ]
            ++ pts
        )


{-| On phones a chart is drawn about 360px wide, so its labels are scaled by
viewBox width / 360 to stay legible (style.css reads --k; desktop ignores it).
-}
fontScale : Float -> Svg.Attribute msg
fontScale w =
    SA.style ("--k:" ++ String.fromFloat (toFloat (round (w / 360 * 100)) / 100))
