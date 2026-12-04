module Graph exposing (Layout, Node, done, emptyLayout, height, init, maxIter, step, width)

{-| A small Fruchterman–Reingold layout with a pull toward each community's
anchor, run a few iterations per animation frame so the page stays live.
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
    }


width : Float
width =
    1200


height : Float
height =
    820


maxIter : Int
maxIter =
    220


emptyLayout : Layout
emptyLayout =
    { key = "", nodes = Array.empty, pos = Array.empty, edges = [], anchors = Dict.empty, iter = 0 }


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


init : String -> List Node -> List ( String, String, Float ) -> Layout
init key nodes edges =
    let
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
            width / 2

        cy =
            height / 2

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
                            ( g, ( cx + ring * 1.3 * cos a, cy + ring * sin a ) )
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
                        ( ax + (hash i - 0.5) * 160, ay + (hash (i + 7919) - 0.5) * 160 )
                    )
                |> Array.fromList

        es =
            edges
                |> List.filterMap
                    (\( a, b, w ) ->
                        Maybe.map2 (\i j -> ( i, j, w )) (Dict.get a index) (Dict.get b index)
                    )
    in
    { key = key, nodes = arr, pos = pos, edges = es, anchors = anchors, iter = 0 }


step : Layout -> Layout
step l =
    let
        n =
            Array.length l.pos

        area =
            width * height

        k =
            sqrt (area / toFloat (Basics.max 1 n)) * 0.42

        k2 =
            k * k

        temp =
            45 * (1 - toFloat l.iter / toFloat maxIter) + 1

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
                    if d2 < 0.01 || d2 > 40000 then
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
                                |> Maybe.withDefault ( width / 2, height / 2 )

                        gx =
                            fx + (ax - x) * 0.05 + (width / 2 - x) * 0.04

                        gy =
                            fy + (ay - y) * 0.05 + (height / 2 - y) * 0.05

                        len =
                            sqrt (gx * gx + gy * gy) + 0.001

                        s =
                            Basics.min len temp / len
                    in
                    ( clamp 20 (width - 20) (x + gx * s), clamp 20 (height - 20) (y + gy * s) )
                )
                l.pos
    in
    { l | pos = moved, iter = l.iter + 1 }
