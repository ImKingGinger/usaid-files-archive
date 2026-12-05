module Graph exposing (Layout, Node, done, emptyLayout, height, init, maxIter, mobileHeight, mobileWidth, step, stepFrame, width)

{-| A small Fruchterman–Reingold layout with a pull toward each community's
anchor. It is deterministic (hash-seeded start, temperature cooling to 0), and
the caller runs it off-screen, several iterations per animation frame, showing
only the settled result.
-}

import Array exposing (Array)
import Dict exposing (Dict)


type alias Node =
    { id : String, group : String, weight : Float }


type alias Layout =
    { key : String
    , nodes : Array Node
    , pos : Array ( Float, Float )
    , edges : List ( Int, Int, Float )
    , anchors : Dict String ( Float, Float )
    , iter : Int
    , w : Float
    , h : Float
    }


width : Float
width =
    1200


height : Float
height =
    820


{-| Portrait canvas for phones: taller than wide, so labels stay legible.
-}
mobileWidth : Float
mobileWidth =
    600


mobileHeight : Float
mobileHeight =
    860


maxIter : Int
maxIter =
    220


emptyLayout : Layout
emptyLayout =
    { key = "", nodes = Array.empty, pos = Array.empty, edges = [], anchors = Dict.empty, iter = 0, w = width, h = height }


done : Layout -> Bool
done l =
    l.iter >= maxIter


{-| Deterministic pseudo-random in [0,1) from an int.
-}
hash : Int -> Float
hash i =
    let
        x =
            sin (toFloat i * 12.9898 + 78.233) * 43758.5453
    in
    x - toFloat (floor x)


init : String -> ( Float, Float ) -> List Node -> List ( String, String, Float ) -> Layout
init key ( w, h ) nodes edges =
    let
        -- scale relative to the desktop canvas; portrait canvases spread
        -- the community anchors vertically instead of horizontally
        sc =
            Basics.min w h / height

        ( sx, sy ) =
            if w >= h then
                ( 1.3, 1 )

            else
                ( 1, 1.3 )

        arr =
            Array.fromList nodes

        index =
            nodes |> List.indexedMap (\i n -> ( n.id, i )) |> Dict.fromList

        groups =
            nodes
                |> List.foldl (\n acc -> Dict.update n.group (\m -> Just (1 + Maybe.withDefault 0 m)) acc) Dict.empty
                |> Dict.toList
                |> List.sortBy (Tuple.second >> negate)
                |> List.map Tuple.first

        ng =
            List.length groups

        cx =
            w / 2

        cy =
            h / 2

        anchors =
            groups
                |> List.indexedMap
                    (\i g ->
                        if i == 0 then
                            ( g, ( cx, cy ) )

                        else
                            let
                                ring =
                                    if i <= 6 then
                                        190

                                    else
                                        280

                                a =
                                    2 * pi * toFloat i / toFloat (Basics.max 1 (Basics.min 6 (ng - 1))) + toFloat i * 0.37
                            in
                            ( g, ( cx + ring * sc * sx * cos a, cy + ring * sc * sy * sin a ) )
                    )
                |> Dict.fromList

        pos =
            nodes
                |> List.indexedMap
                    (\i n ->
                        let
                            ( ax, ay ) =
                                Dict.get n.group anchors |> Maybe.withDefault ( cx, cy )
                        in
                        ( ax + (hash i - 0.5) * 160 * sc, ay + (hash (i + 7919) - 0.5) * 160 * sc )
                    )
                |> Array.fromList

        es =
            edges
                |> List.filterMap
                    (\( a, b, wt ) ->
                        Maybe.map2 (\i j -> ( i, j, wt )) (Dict.get a index) (Dict.get b index)
                    )
    in
    { key = key
    , nodes = arr
    , pos = pos
    , edges = es
    , anchors = anchors
    , iter =
        if List.isEmpty nodes then
            maxIter

        else
            0
    , w = w
    , h = h
    }


{-| As many iterations as fit one animation frame for this many nodes
(each costs about n² pair checks).
-}
stepFrame : Layout -> Layout
stepFrame l =
    let
        n =
            Basics.max 1 (Array.length l.pos)

        k =
            clamp 1 maxIter (400000 // (n * n))

        go i acc =
            if i <= 0 || done acc then
                acc

            else
                go (i - 1) (step acc)
    in
    go k l


step : Layout -> Layout
step l =
    let
        n =
            Array.length l.pos

        width_ =
            l.w

        height_ =
            l.h

        area =
            width_ * height_

        sc =
            Basics.min width_ height_ / height

        cutoff =
            40000 * sc * sc

        k =
            sqrt (area / toFloat (Basics.max 1 n)) * 0.42

        k2 =
            k * k

        -- cools linearly to exactly 0 on the last iteration, so the
        -- settled picture does not jitter
        temp =
            45 * sc * Basics.max 0 (1 - toFloat (l.iter + 1) / toFloat maxIter)

        plist =
            Array.toList l.pos

        repulse ( x, y ) =
            List.foldl
                (\( ox, oy ) ( fx, fy ) ->
                    let
                        dx =
                            x - ox

                        dy =
                            y - oy

                        d2 =
                            dx * dx + dy * dy
                    in
                    if d2 < 0.01 || d2 > cutoff then
                        ( fx, fy )

                    else
                        ( fx + dx * k2 / d2, fy + dy * k2 / d2 )
                )
                ( 0, 0 )
                plist

        rep =
            Array.map repulse l.pos

        addAt i ( dx, dy ) arr =
            case Array.get i arr of
                Just ( fx, fy ) ->
                    Array.set i ( fx + dx, fy + dy ) arr

                Nothing ->
                    arr

        withEdges =
            List.foldl
                (\( i, j, w ) acc ->
                    case ( Array.get i l.pos, Array.get j l.pos ) of
                        ( Just ( xi, yi ), Just ( xj, yj ) ) ->
                            let
                                dx =
                                    xj - xi

                                dy =
                                    yj - yi

                                d =
                                    sqrt (dx * dx + dy * dy) + 0.01

                                f =
                                    d / k * (0.6 + logBase 2 (1 + w) * 0.35)
                            in
                            acc |> addAt i ( dx / d * f, dy / d * f ) |> addAt j ( -dx / d * f, -dy / d * f )

                        _ ->
                            acc
                )
                rep
                l.edges

        moved =
            Array.indexedMap
                (\i ( x, y ) ->
                    let
                        ( fx, fy ) =
                            Array.get i withEdges |> Maybe.withDefault ( 0, 0 )

                        ( ax, ay ) =
                            Array.get i l.nodes
                                |> Maybe.andThen (\nd -> Dict.get nd.group l.anchors)
                                |> Maybe.withDefault ( width_ / 2, height_ / 2 )

                        gx =
                            fx + (ax - x) * 0.05 + (width_ / 2 - x) * 0.04

                        gy =
                            fy + (ay - y) * 0.05 + (height_ / 2 - y) * 0.05

                        len =
                            sqrt (gx * gx + gy * gy) + 0.001

                        s =
                            Basics.min len temp / len
                    in
                    ( clamp 20 (width_ - 20) (x + gx * s), clamp 20 (height_ - 20) (y + gy * s) )
                )
                l.pos
        iter =
            l.iter + 1
    in
    if iter >= maxIter && height_ > width_ then
        -- portrait (phone) canvas: stretch the settled picture to fill it,
        -- leaving room on the right for labels
        { l | pos = fit width_ height_ moved, iter = iter }

    else
        { l | pos = moved, iter = iter }


fit : Float -> Float -> Array ( Float, Float ) -> Array ( Float, Float )
fit w h pos =
    let
        xs =
            Array.toList (Array.map Tuple.first pos)

        ys =
            Array.toList (Array.map Tuple.second pos)

        lo l =
            List.minimum l |> Maybe.withDefault 0

        hi l =
            List.maximum l |> Maybe.withDefault 1

        ( x0, x1 ) =
            ( lo xs, hi xs )

        ( y0, y1 ) =
            ( lo ys, hi ys )

        sx =
            (w - 24 - 130) / Basics.max 1 (x1 - x0)

        sy =
            (h - 30 - 30) / Basics.max 1 (y1 - y0)
    in
    Array.map (\( x, y ) -> ( 24 + (x - x0) * sx, 30 + (y - y0) * sy )) pos
