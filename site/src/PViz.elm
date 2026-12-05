module PViz exposing
    ( FlowNode
    , graphSpec
    , matrixSvg
    , agencyTotals
    , funderKindColor
    , orgFlow
    , sankey
    , viewFlow
    , viewGraph
    , viewMatrix
    , viewTimelinePage
    )

import Array
import Chart
import Data exposing (Entities)
import Dict exposing (Dict)
import Enriched
import Graph
import Html exposing (..)
import Html.Attributes exposing (..)
import Html.Events exposing (..)
import Json.Decode as D
import Money
import Set exposing (Set)
import Svg
import Svg.Attributes as SA
import Svg.Events as SE
import Types exposing (..)
import Ui exposing (..)


f : Float -> String
f x =
    String.fromFloat (toFloat (round (x * 10)) / 10)


qget : String -> Q -> String
qget k q =
    Dict.get k q |> Maybe.withDefault ""



-- NETWORK GRAPH


{-| Which people and edges the graph shows for a query, plus a cache key.
-}
graphSpec : Model -> Entities -> Q -> ( String, List Graph.Node, List ( String, String, Float ) )
graphSpec model ents q =
    let
        org =
            qget "org" q

        comm =
            qget "comm" q

        cap =
            case qget "n" q of
                "all" ->
                    10000

                s ->
                    String.toInt s |> Maybe.withDefault 200

        metric pid =
            Dict.get pid model.an.metrics

        wOf pid =
            metric pid |> Maybe.map .weighted |> Maybe.withDefault 0

        commOf pid =
            metric pid |> Maybe.map .community |> Maybe.withDefault "?"

        base =
            ents.neighbors |> Dict.keys

        members =
            if org /= "" then
                let
                    core =
                        orgCore ents org

                    nb =
                        core |> List.concatMap (\pid -> Dict.get pid ents.neighbors |> Maybe.withDefault [] |> List.map Tuple.first)
                in
                if List.isEmpty core then
                    -- nobody from the org on a header: people who appear in
                    -- its documents instead
                    orgDocPeople model ents org |> List.map Tuple.first

                else
                    Set.toList (Set.fromList (core ++ nb))

            else if comm /= "" then
                base |> List.filter (\pid -> commOf pid == comm)

            else
                base

        chosen =
            members |> List.sortBy (wOf >> negate) |> List.take cap

        chosenSet =
            Set.fromList chosen

        nodes =
            chosen
                |> List.sort
                |> List.map (\pid -> { id = pid, group = commOf pid, weight = wOf pid })

        edges =
            ents.edges
                |> List.filter (\e -> Set.member e.a chosenSet && Set.member e.b chosenSet)
                |> List.map (\e -> ( e.a, e.b, toFloat (List.length e.docs) ))

        -- filter params plus a fingerprint of exactly which people (and
        -- which community each sits in) are laid out; never load-progress
        -- counts, so a reload of the same data keeps the same picture
        fingerprint =
            nodes
                |> List.foldl (\nd h -> fnv (fnv h nd.id) nd.group) 2166136261

        key =
            org ++ "|" ++ comm ++ "|" ++ String.fromInt cap ++ "|" ++ String.fromInt (List.length nodes) ++ "|" ++ String.fromInt (List.length edges) ++ "|" ++ String.fromInt fingerprint
    in
    ( key, nodes, edges )


{-| A deterministic string hash folded into an accumulator.
-}
fnv : Int -> String -> Int
fnv h0 str =
    String.foldl (\c h -> modBy 4294967291 (h * 33 + Char.toCode c)) (modBy 4294967291 (h0 * 31 + 7)) str


{-| People whose email domain puts them at the org (and who have contacts).
-}
orgCore : Entities -> String -> List String
orgCore ents org =
    ents.neighbors
        |> Dict.keys
        |> List.filter (\pid -> (Dict.get pid ents.people |> Maybe.andThen Data.primaryOrg) == Just org)


{-| People who appear (header or named) in an org's documents, with how
many of those documents, most first.
-}
orgDocPeople : Model -> Entities -> String -> List ( String, Int )
orgDocPeople model ents org =
    case Dict.get org ents.orgs of
        Just o ->
            o.docs
                |> List.filterMap (\d -> Dict.get d model.docIndex)
                |> List.concatMap (\d -> uniqL d.people)
                |> List.foldl (\pid -> Dict.update pid (\c -> Just (1 + Maybe.withDefault 0 c))) Dict.empty
                |> Dict.toList
                |> List.sortBy (Tuple.second >> negate)

        Nothing ->
            []


viewGraph : Model -> Entities -> Q -> Html Msg
viewGraph model ents q =
    let
        l =
            model.layout

        colorBy =
            if qget "color" q == "org" then
                "org"

            else
                "comm"

        nodes =
            Array.toList l.nodes

        pos =
            l.pos

        maxW =
            nodes |> List.map .weight |> List.maximum |> Maybe.withDefault 1

        settled =
            Graph.done l && List.length nodes > 0

        -- mouse hover wins; on touch a tapped node stays selected
        hovered =
            if model.hoverNode /= "" then
                model.hoverNode

            else
                model.selNode

        hoverNbrs =
            if hovered == "" then
                Set.empty

            else
                Dict.get hovered ents.neighbors |> Maybe.withDefault [] |> List.map Tuple.first |> Set.fromList

        labelled =
            nodes
                |> List.indexedMap (\i n -> ( n, Array.get i pos |> Maybe.withDefault ( 0, 0 ) ))
                |> List.sortBy (\( n, _ ) -> negate n.weight)
                |> List.take 60
                |> List.foldl
                    (\( n, ( x, y ) ) acc ->
                        if List.length acc >= maxLabels || List.any (\( _, ( ax, ay ) ) -> abs (ax - x) < labelW && abs (ay - y) < labelH) acc then
                            acc

                        else
                            ( n.id, ( x, y ) ) :: acc
                    )
                    []
                |> List.map Tuple.first
                |> Set.fromList

        -- phone canvas: bigger labels (see .graph.m .gl), so fewer of them
        ( maxLabels, labelW, labelH ) =
            if model.mobile then
                ( 22, 150, 22 )

            else
                ( 34, 95, 13 )

        -- touch hit areas: up to 31 units, but never past half the way to
        -- the nearest other node, so a tap selects the closest node
        hitR i =
            case Array.get i pos of
                Just ( x, y ) ->
                    let
                        d2 =
                            Array.foldl
                                (\( ox, oy ) ( best, j ) ->
                                    if j == i then
                                        ( best, j + 1 )

                                    else
                                        ( Basics.min best ((ox - x) * (ox - x) + (oy - y) * (oy - y)), j + 1 )
                                )
                                ( 31 * 31 * 4, 0 )
                                pos
                                |> Tuple.first
                    in
                    Basics.max 4 (Basics.min 31 (sqrt d2 / 2))

                Nothing ->
                    4

        colorOf n =
            if colorBy == "org" then
                Dict.get n.id ents.people |> Maybe.map (personCat ents >> catColor) |> Maybe.withDefault otherColor

            else
                communityColor model n.group

        sizeOf n =
            3 + 9 * sqrt (n.weight / Basics.max 1 maxW)

        edgeSvg ( i, j, w ) =
            case ( Array.get i pos, Array.get j pos ) of
                ( Just ( x1, y1 ), Just ( x2, y2 ) ) ->
                    let
                        ai =
                            Array.get i l.nodes |> Maybe.map .id |> Maybe.withDefault ""

                        aj =
                            Array.get j l.nodes |> Maybe.map .id |> Maybe.withDefault ""

                        hot =
                            hovered /= "" && (ai == hovered || aj == hovered)
                    in
                    Svg.line
                        [ SA.x1 (f x1)
                        , SA.y1 (f y1)
                        , SA.x2 (f x2)
                        , SA.y2 (f y2)
                        , SA.strokeWidth (f (Basics.min 4 (0.4 + logBase 2 (1 + w) * 0.5)))
                        , SA.class
                            (if hot then
                                "ge hot"

                             else if hovered /= "" then
                                "ge dim"

                             else
                                "ge"
                            )
                        ]
                        []

                _ ->
                    Svg.text ""

        nodeSvg i n =
            case Array.get i pos of
                Just ( x, y ) ->
                    let
                        s =
                            sizeOf n

                        name =
                            personName ents n.id

                        isHot =
                            n.id == hovered || Set.member n.id hoverNbrs

                        -- phones: neighbours' labels would bury the canvas;
                        -- they stay lit, only the selected node is named
                        showLabel =
                            Set.member n.id labelled
                                || (if model.mobile then
                                        n.id == hovered

                                    else
                                        isHot
                                   )
                    in
                    Svg.g
                        [ SE.stopPropagationOn "click" (D.succeed ( NodeClick n.id, True ))
                        , SE.onMouseOver (HoverNode n.id)
                        , SE.onMouseOut (HoverNode "")
                        , SA.class
                            (if hovered /= "" && not isHot then
                                "gn dim"

                             else
                                "gn"
                            )
                        ]
                        [ Svg.title [] [ Svg.text (name ++ " · " ++ (Dict.get n.id ents.people |> Maybe.andThen (Data.orgOf ents) |> Maybe.map .name |> Maybe.withDefault "?") ++ " · weighted degree " ++ f n.weight) ]
                        , if model.mobile then
                            -- a finger-sized invisible hit area
                            Svg.circle [ SA.cx (f x), SA.cy (f y), SA.r (f (hitR i)), SA.class "ghit" ] []

                          else
                            Svg.text ""
                        , if n.id == model.selNode then
                            Svg.rect [ SA.x (f (x - s / 2 - 4)), SA.y (f (y - s / 2 - 4)), SA.width (f (s + 8)), SA.height (f (s + 8)), SA.class "gsel" ] []

                          else
                            Svg.text ""
                        , Svg.rect [ SA.x (f (x - s / 2)), SA.y (f (y - s / 2)), SA.width (f s), SA.height (f s), SA.fill (colorOf n) ] []
                        , Svg.text_
                            [ SA.x (f (x + s / 2 + 3))
                            , SA.y (f (y + 3))

                            -- unlabelled names are drawn too but only shown once
                            -- you zoom in far enough for them to fit (graphzoom.js)
                            , SA.class
                                (if showLabel then
                                    "gl"

                                 else
                                    "gl gx"
                                )
                            ]
                            [ Svg.text name ]
                        ]

                Nothing ->
                    Svg.text ""

        groups =
            nodes
                |> List.foldl (\n -> Dict.update n.group (\c -> Just (1 + Maybe.withDefault 0 c))) Dict.empty

        commLegend =
            model.an.communities
                |> List.filter (\c -> Dict.member c.id groups || qget "comm" q == c.id)
                |> List.take 14
                |> List.map
                    (\c ->
                        a [ class "bar-row", href (withQ "/#/graph" (Dict.fromList [ ( "comm", c.id ) ])) ]
                            [ span [ class "bl" ] [ swatch (communityColor model c.id), text (clip 30 c.label) ]
                            , span [ class "bn" ] [ text (String.fromInt c.size) ]
                            ]
                    )

        orgFilters =
            topOrgIds ents 14
                |> (::) "usaid"
                |> List.map
                    (\o ->
                        a [ classList [ ( "chip", True ), ( "on", qget "org" q == o ) ], href (withQ "/#/graph" (Dict.fromList [ ( "org", o ), ( "color", qget "color" q ) ])) ]
                            [ swatch (catColor (orgCat ents o)), text (orgName ents o) ]
                    )

        hoverInfo =
            case Dict.get hovered ents.people of
                Just p ->
                    let
                        contacts =
                            Dict.get p.id ents.neighbors
                                |> Maybe.withDefault []
                                |> List.map (Tuple.mapSecond List.length)
                                |> List.sortBy (Tuple.second >> negate)
                    in
                    div [ class "ginfo" ]
                        [ div [ class "ginfo-h" ]
                            [ strong [] [ text p.name ]
                            , if model.selNode == p.id then
                                button [ class "x", onClick (SelectNode ""), title "Clear selection" ] [ text "×" ]

                              else
                                text ""
                            ]
                        , div [ class "muted small" ] [ text (mainTitle p |> Maybe.withDefault "") ]
                        , div [ class "small" ] [ text (Data.orgOf ents p |> Maybe.map .name |> Maybe.withDefault "") ]
                        , div [ class "small" ] [ text (String.fromInt (Set.size hoverNbrs) ++ " contacts · " ++ String.fromInt (docCount p) ++ " docs") ]
                        , if model.selNode == p.id then
                            div [ class "gsel-b" ]
                                [ a [ href (personHref ents p.id), class "btn primary" ] [ text ("Open " ++ p.name ++ " →") ]
                                , div [ class "k" ] [ text "CONTACTS (SHARED HEADERS)" ]
                                , div [ class "chips" ]
                                    (contacts
                                        |> List.take 12
                                        |> List.map
                                            (\( cid, c ) ->
                                                if List.any (\nd -> nd.id == cid) nodes then
                                                    button [ class "chip", onClick (SelectNode cid) ] [ text (personName ents cid ++ " · " ++ String.fromInt c) ]

                                                else
                                                    a [ class "chip", href (personHref ents cid) ] [ text (personName ents cid ++ " · " ++ String.fromInt c) ]
                                            )
                                    )
                                ]

                          else
                            text ""
                        ]

                Nothing ->
                    div [ class "ginfo muted small" ]
                        [ span [ class "on-fine" ] [ text "Hover a node to see its contacts; click to open the person." ]
                        , span [ class "on-coarse" ] [ text "Tap a node to see its contacts, then open the person." ]
                        ]

        qWith k v =
            withQ "/#/graph" (Dict.insert k v q)

        progress =
            if model.analysisFile == Pending then
                "waiting for analysis.json…"

            else if settled then
                "settled"

            else if l.key == "" || List.isEmpty nodes then
                "laying out…"

            else
                "laying out " ++ String.fromInt (100 * l.iter // Graph.maxIter) ++ "%"

        ( gw, gh ) =
            if settled then
                ( l.w, l.h )

            else if model.mobile then
                ( Graph.mobileWidth, Graph.mobileHeight )

            else
                ( Graph.width, Graph.height )

        canvas =
            Svg.svg
                [ SA.viewBox ("0 0 " ++ f gw ++ " " ++ f gh)
                , SA.class
                    (if model.mobile then
                        "graph m"

                     else
                        "graph"
                    )
                , SE.on "pointerdown" (D.map SetPointer (D.oneOf [ D.field "pointerType" D.string, D.succeed "mouse" ]))
                , SE.onClick (SelectNode "")
                , SA.id "gcanvas"

                -- graphzoom.js pans/zooms the "gvp" group and resets when the key changes
                , Html.Attributes.attribute "data-key" l.key
                ]
                (if settled then
                    [ Svg.rect [ SA.x "0", SA.y "0", SA.width (f gw), SA.height (f gh), SA.class "gbg" ] []
                    , Svg.g [ SA.class "gvp" ] (List.map edgeSvg l.edges ++ List.indexedMap nodeSvg nodes)
                    ]

                 else
                    -- the layout runs off-screen; show progress, not thrashing nodes
                    [ Svg.text_ [ SA.x (f (gw / 2)), SA.y (f (gh / 2)), SA.textAnchor "middle", SA.class "gwait" ] [ Svg.text progress ] ]
                )

        infoPanel =
            if model.mobile then
                -- phones: a selected node's details slide up as a bottom
                -- sheet, so they show without scrolling past the canvas
                panel
                    (if model.selNode /= "" then
                        "gsheet"

                     else
                        ""
                    )
                    "INFO"
                    "Selected"
                    []
                    [ hoverInfo ]

            else
                panel "" "INFO" "Hover" [] [ hoverInfo ]
    in
    div [ class "page" ]
        [ div [ class "pagehead" ]
            [ h1 [] [ text "Network graph" ]
            , span [ class "pagesub" ] [ text (String.fromInt (List.length nodes) ++ " people · " ++ String.fromInt (List.length l.edges) ++ " links (shared message headers) · " ++ progress) ]
            ]
        , div [ class "controls" ]
            [ div [ class "seg-group" ]
                [ segLink (qWith "color" "") (colorBy == "comm") "Color: community"
                , segLink (qWith "color" "org") (colorBy == "org") "Color: org type"
                ]
            , div [ class "seg-group" ]
                [ segLink (qWith "n" "100") (qget "n" q == "100") "Top 100"
                , segLink (qWith "n" "") (qget "n" q == "") "Top 200"
                , segLink (qWith "n" "all") (qget "n" q == "all") "All"
                ]
            , if qget "org" q /= "" || qget "comm" q /= "" then
                a [ href "/#/graph", class "clear" ] [ text "× clear filter" ]

              else
                text ""
            , sourceTag model "communities"
            ]
        , if qget "org" q /= "" && List.isEmpty (orgCore ents (qget "org" q)) then
            p [ class "notice" ]
                [ strong [] [ text (orgName ents (qget "org" q) ++ ": nobody from this org is on a message header, so it has no contacts of its own. ") ]
                , text
                    ("Showing instead the "
                        ++ plural (List.length nodes) "person"
                        ++ " who appear in its "
                        ++ plural (Dict.get (qget "org" q) ents.orgs |> Maybe.map (.docs >> List.length) |> Maybe.withDefault 0) "document"
                        ++ " (sender, recipient or named). "
                    )
                , a [ href (docsHref { emptyFilters | org = qget "org" q, sort = "date-asc" }) ] [ text "its documents →" ]
                ]

          else
            text ""
        , div [ class "grid" ]
            [ panel "s9 flush" "GRPH" "Force-directed layout" [ span [ class "hint on-fine" ] [ text "drag = pan · ctrl+scroll / pinch = zoom · click = open" ], span [ class "hint on-coarse" ] [ text "drag = pan · pinch = zoom · tap = select" ] ]
                [ div [ class "gwrap" ]
                    [ canvas
                    , div [ class "gzoom", attribute "role" "group", attribute "aria-label" "Zoom" ]
                        [ button [ attribute "data-zoom" "in", title "Zoom in", attribute "aria-label" "Zoom in" ] [ text "+" ]
                        , button [ attribute "data-zoom" "out", title "Zoom out", attribute "aria-label" "Zoom out" ] [ text "−" ]
                        , button [ attribute "data-zoom" "fit", title "Reset view", attribute "aria-label" "Reset view" ] [ text "FIT" ]
                        ]
                    ]
                ]
            , div [ class "s3 stack" ]
                [ infoPanel
                , panel "" "COMM" "Communities" [ sourceTag model "communities" ] (if List.isEmpty commLegend then [ empty "No communities." ] else commLegend)
                , panel "" "ORG" "Filter: org + its contacts" [] [ div [ class "chips" ] orgFilters ]
                , if colorBy == "org" then
                    panel "" "KEY" "Org types" [] [ catLegend ]

                  else
                    text ""
                ]
            ]
        ]



-- MATRIX


{-| Org × org heatmap. mode: "cooc" (docs naming both), "lift" (observed /
expected), "links" (person pairs on shared headers).
-}
matrixSvg : Model -> Entities -> String -> List String -> Bool -> Html Msg
matrixSvg model ents mode allOrgIds compact =
    let
        -- rows/columns that are empty in this mode are dropped
        orgIds =
            allOrgIds |> List.filter (\a -> List.any (\b -> b /= a && value a b > 0) allOrgIds)

        docs =
            Dict.values model.docIndex

        nDocs =
            toFloat (Basics.max 1 (List.length docs))

        orgSet =
            Set.fromList allOrgIds

        single =
            docs |> List.foldl (\d acc -> List.foldl (\o -> Dict.update o (\c -> Just (1 + Maybe.withDefault 0 c))) acc (List.filter (\o -> Set.member o orgSet) (uniqL d.orgs))) Dict.empty

        pairs =
            docs
                |> List.foldl
                    (\d acc ->
                        let
                            os =
                                List.filter (\o -> Set.member o orgSet) (uniqL d.orgs)
                        in
                        List.foldl (\a acc2 -> List.foldl (\b acc3 -> if a < b then Dict.update ( a, b ) (\c -> Just (1 + Maybe.withDefault 0 c)) acc3 else acc3) acc2 os) acc os
                    )
                    Dict.empty

        links a b =
            Dict.get ( Basics.min a b, Basics.max a b ) ents.orgPairs |> Maybe.map List.length |> Maybe.withDefault 0

        cooc a b =
            Dict.get ( Basics.min a b, Basics.max a b ) pairs |> Maybe.withDefault 0

        lift a b =
            let
                c =
                    toFloat (cooc a b)

                ca =
                    toFloat (Dict.get a single |> Maybe.withDefault 1)

                cb =
                    toFloat (Dict.get b single |> Maybe.withDefault 1)
            in
            c * nDocs / Basics.max 1 (ca * cb)

        value a b =
            case mode of
                "lift" ->
                    lift a b

                "links" ->
                    toFloat (links a b)

                _ ->
                    toFloat (cooc a b)

        offVals =
            allOrgIds |> List.concatMap (\a -> orgIds |> List.filter (\b -> b /= a) |> List.map (value a)) |> List.filter (\v -> v > 0)

        top =
            if mode == "lift" then
                4

            else
                offVals |> List.maximum |> Maybe.withDefault 1

        n =
            List.length orgIds

        lbl =
            if compact then
                104

            else
                150

        cs =
            if compact then
                19

            else
                22

        size =
            lbl + toFloat n * cs + 4

        fmt v =
            if mode == "lift" then
                fixed 1 v ++ "×"

            else
                String.fromInt (round v)

        cell r a c b =
            if a == b then
                Svg.g [ SE.onClick (GoTo (orgHref ents a)), SA.class "mc" ]
                    [ Svg.title [] [ Svg.text (orgName ents a ++ ": " ++ String.fromInt (Dict.get a single |> Maybe.withDefault 0) ++ " docs of its own") ]
                    , Svg.rect [ SA.x (f (lbl + toFloat c * cs)), SA.y (f (lbl + toFloat r * cs)), SA.width (f (cs - 1)), SA.height (f (cs - 1)), SA.class "diag" ] []
                    , if mode == "cooc" && not compact then
                        Svg.text_ [ SA.x (f (lbl + toFloat c * cs + cs / 2 - 0.5)), SA.y (f (lbl + toFloat r * cs + cs / 2 + 3)), SA.textAnchor "middle", SA.class "mv diagv" ] [ Svg.text (String.fromInt (Dict.get a single |> Maybe.withDefault 0)) ]

                      else
                        Svg.text ""
                    ]

            else
                let
                    v =
                        value a b

                    t =
                        if mode == "lift" then
                            clamp 0 1 (logBase 2 (Basics.max 1 v) / 2)

                        else
                            sqrt (v / Basics.max 1 top)

                    href_ =
                        if mode == "links" then
                            pairHref a b

                        else
                            docsHref { emptyFilters | org = a, org2 = b, sort = "date-asc" }
                in
                Svg.g
                    (if v > 0 then
                        [ SE.onClick (GoTo href_), SA.class "mc" ]

                     else
                        [ SA.class "mc0" ]
                    )
                    [ Svg.title [] [ Svg.text (orgName ents a ++ " × " ++ orgName ents b ++ ": " ++ fmt v ++ (if mode == "lift" then " (" ++ String.fromInt (cooc a b) ++ " docs)" else "")) ]
                    , Svg.rect
                        [ SA.x (f (lbl + toFloat c * cs))
                        , SA.y (f (lbl + toFloat r * cs))
                        , SA.width (f (cs - 1))
                        , SA.height (f (cs - 1))
                        , SA.fill
                            (if v <= 0 then
                                "#121417"

                             else
                                Chart.heat (0.12 + 0.88 * t)
                            )
                        ]
                        []
                    , if not compact && v > 0 then
                        Svg.text_ [ SA.x (f (lbl + toFloat c * cs + cs / 2 - 0.5)), SA.y (f (lbl + toFloat r * cs + cs / 2 + 3)), SA.textAnchor "middle", SA.class (if t > 0.55 then "mv dark" else "mv") ]
                            [ Svg.text
                                (if mode == "lift" then
                                    fixed 1 v

                                 else
                                    String.fromInt (round v)
                                )
                            ]

                      else
                        Svg.text ""
                    ]

        rowLabels =
            List.indexedMap
                (\r a ->
                    Svg.g [ SE.onClick (GoTo (orgHref ents a)), SA.class "ml" ]
                        [ Svg.rect [ SA.x "0", SA.y (f (lbl + toFloat r * cs + cs / 2 - 3.5)), SA.width "6", SA.height "6", SA.fill (catColor (orgCat ents a)) ] []
                        , Svg.text_ [ SA.x "9", SA.y (f (lbl + toFloat r * cs + cs / 2 + 3)), SA.class "axl lbl" ] [ Svg.text (clip (if compact then 13 else 22) (orgName ents a)) ]
                        ]
                )
                orgIds

        colLabels =
            List.indexedMap
                (\c a ->
                    let
                        x =
                            lbl + toFloat c * cs + cs / 2 + 3

                        y =
                            lbl - 4
                    in
                    Svg.g [ SE.onClick (GoTo (orgHref ents a)), SA.class "ml" ]
                        [ Svg.text_ [ SA.x (f x), SA.y (f y), SA.transform ("rotate(-60 " ++ f x ++ " " ++ f y ++ ")"), SA.class "axl lbl" ] [ Svg.text (clip (if compact then 13 else 22) (orgName ents a)) ] ]
                )
                orgIds
    in
    Svg.svg [ SA.viewBox ("0 0 " ++ f (size + 70) ++ " " ++ f size), SA.class "chart matrix" ]
        (rowLabels
            ++ colLabels
            ++ List.concat (List.indexedMap (\r a -> List.indexedMap (\c b -> cell r a c b) orgIds) orgIds)
        )


{-| Swatch + short linked name, for narrow tables.
-}
orgMini : Entities -> String -> Html Msg
orgMini ents oid =
    a [ href (orgHref ents oid), title (orgName ents oid) ] [ swatch (catColor (orgCat ents oid)), text (" " ++ clip 22 (orgName ents oid)) ]


uniqL : List comparable -> List comparable
uniqL =
    Set.fromList >> Set.toList


viewMatrix : Model -> Entities -> Q -> Html Msg
viewMatrix model ents q =
    let
        mode =
            case qget "mode" q of
                "" ->
                    "cooc"

                m ->
                    m

        n =
            qget "n" q |> String.toInt |> Maybe.withDefault 24

        orgIds =
            ents.orgs |> Dict.values |> List.sortBy (\o -> negate (List.length o.docs)) |> List.take n |> List.map .id

        qWith k v =
            withQ "/#/matrix" (Dict.insert k v q)

        topLift =
            model.an.cooc
                |> List.filter (\c -> c.docs >= 3)
                |> List.sortBy (\c -> negate c.lift)
                |> List.take 30

        desc =
            case mode of
                "lift" ->
                    "Lift = how many more documents name both orgs than chance would predict from how often each appears. 1× = independent; 4×+ saturates. Diagonal left blank; rows with no pair are hidden."

                "links" ->
                    "Number of person pairs (one from each org) who share a message header. Click a cell for the contacts. Diagonal left blank; orgs with no cross-org link are hidden."

                _ ->
                    "Documents naming both organizations. Diagonal (grey) = the org's own document count. Click a cell for the documents."
    in
    div [ class "page" ]
        [ div [ class "pagehead" ]
            [ h1 [] [ text "Org × org matrix" ]
            , span [ class "pagesub" ] [ text desc ]
            ]
        , div [ class "controls" ]
            [ div [ class "seg-group" ]
                [ segLink (qWith "mode" "cooc") (mode == "cooc") "Co-mentions"
                , segLink (qWith "mode" "lift") (mode == "lift") "Lift"
                , segLink (qWith "mode" "links") (mode == "links") "Email links"
                ]
            , div [ class "seg-group" ]
                [ segLink (qWith "n" "16") (n == 16) "Top 16"
                , segLink (qWith "n" "24") (n == 24) "Top 24"
                , segLink (qWith "n" "36") (n == 36) "Top 36"
                ]
            ]
        , div [ class "grid" ]
            [ panel "s8 flush" "MTRX" ("Adjacency heatmap · " ++ mode) [ span [ class "hint" ] [ text "click a cell" ] ]
                [ div [ class "matrix-wrap xs" ] [ matrixSvg model ents mode orgIds False ]
                , if model.mobile then
                    xsHint

                  else
                    text ""
                ]
            , panel "s4 flush" "LIFT" "Strongest pairings by lift (≥3 docs)" [ sourceTag model "org_cooccurrence" ]
                [ tbl [ tht "Org A", tht "Org B", thn "Docs", thn "Lift" ]
                    (List.map
                        (\c ->
                            tr []
                                [ td [ class "clipcell narrow" ] [ orgMini ents c.a ]
                                , td [ class "clipcell narrow" ] [ orgMini ents c.b ]
                                , tdn [ numLink (docsHref { emptyFilters | org = c.a, org2 = c.b, sort = "date-asc" }) (String.fromInt c.docs) ]
                                , tdn [ text (fixed 1 c.lift ++ "×") ]
                                ]
                        )
                        topLift
                    )
                ]
            ]
        ]



-- SWIMLANE TIMELINE PAGE


viewTimelinePage : Model -> Entities -> Q -> Html Msg
viewTimelinePage model ents q =
    let
        by =
            case qget "by" q of
                "" ->
                    "org"

                b ->
                    b

        docs =
            Dict.values model.docIndex

        n =
            qget "n" q |> String.toInt |> Maybe.withDefault 24

        chosenOrgs =
            case qget "orgs" q of
                "" ->
                    ents.orgs |> Dict.values |> List.sortBy (\o -> negate (List.length o.docs)) |> List.take n |> List.map .id

                s ->
                    String.split "," s

        lanes =
            case by of
                "person" ->
                    ents.people
                        |> Dict.values
                        |> List.sortBy (docCount >> negate)
                        |> List.take n
                        |> List.map
                            (\p ->
                                { id = p.id
                                , label = p.name
                                , color = catColor (personCat ents p)
                                , href = personHref ents p.id
                                , docs = docsFor model (Data.allDocs p)
                                , cellHref = monthDocsHref { emptyFilters | person = p.id }
                                }
                            )

                "type" ->
                    docs
                        |> List.map .type_
                        |> uniqL
                        |> List.map (\t -> ( t, List.filter (\d -> d.type_ == t) docs ))
                        |> List.sortBy (Tuple.second >> List.length >> negate)
                        |> List.map
                            (\( t, ds ) ->
                                { id = t
                                , label = t ++ " (" ++ String.fromInt (List.length ds) ++ ")"
                                , color = typeColor t
                                , href = docsHref { emptyFilters | docType = t }
                                , docs = ds
                                , cellHref = monthDocsHref { emptyFilters | docType = t }
                                }
                            )

                "community" ->
                    model.an.communities
                        |> List.take n
                        |> List.map
                            (\c ->
                                let
                                    ids =
                                        c.people |> List.filterMap (\pid -> Dict.get pid ents.people) |> List.concatMap Data.allDocs |> uniqL
                                in
                                { id = c.id
                                , label = c.label
                                , color = communityColor model c.id
                                , href = "/#/graph?comm=" ++ c.id
                                , docs = docsFor model ids
                                , cellHref = \m -> "/#/graph?comm=" ++ c.id ++ "&m=" ++ m
                                }
                            )

                _ ->
                    chosenOrgs |> List.map (\o -> orgLane ents emptyFilters o (List.filter (\d -> List.member o d.orgs) docs))

        qWith k v =
            withQ "/#/timeline" (Dict.insert k v q)
    in
    div [ class "page" ]
        [ div [ class "pagehead" ]
            [ h1 [] [ text "Swimlane timeline" ]
            , span [ class "pagesub" ] [ text "One lane per entity, one cell per month; bigger, brighter = more documents. Click a cell to read that month." ]
            ]
        , div [ class "controls" ]
            [ div [ class "seg-group" ]
                [ segLink (qWith "by" "org") (by == "org") "Orgs"
                , segLink (qWith "by" "person") (by == "person") "People"
                , segLink (qWith "by" "type") (by == "type") "Doc types"
                , segLink (qWith "by" "community") (by == "community") "Communities"
                ]
            , div [ class "seg-group" ]
                [ segLink (qWith "n" "12") (n == 12) "12"
                , segLink (qWith "n" "24") (n == 24) "24"
                , segLink (qWith "n" "40") (n == 40) "40"
                ]
            ]
        , panel "flush" "LANE" ("Lanes by " ++ by) [] [ swimlanes model lanes ]
        , panel "flush" "ACTV" "All documents · by type · same month axis as the lanes" [] [ div [ class "lanes" ] [ activityWith { w = 980, padL = 150, padR = 8 } model ents "type" emptyFilters docs 110 ] ]
        ]



-- SANKEY


type alias FlowNode =
    { id : String, label : String, href : String, color : String }


{-| Three columns: sources on the left flow into the middle; sources on the
right flow into the middle from the other side. Flows: (from, to, amount).
-}
sankey :
    { w : Float
    , h : Float
    , left : List FlowNode
    , mid : List FlowNode
    , right : List FlowNode
    , leftFlows : List ( String, String, Float )
    , rightFlows : List ( String, String, Float )
    , sqrtScale : Bool
    , leftNote : List String
    }
    -> Html Msg
sankey cfg =
    let
        sc v =
            if cfg.sqrtScale then
                sqrt v

            else
                v

        sumBy key fl id =
            fl |> List.filter (\fl_ -> key fl_ == id) |> List.map (\( _, _, v ) -> sc v) |> List.sum

        first ( a, _, _ ) =
            a

        second ( _, b, _ ) =
            b

        leftH =
            List.map (\n -> ( n, sumBy first cfg.leftFlows n.id )) cfg.left |> List.filter (\( _, v ) -> v > 0)

        rightH =
            List.map (\n -> ( n, sumBy first cfg.rightFlows n.id )) cfg.right |> List.filter (\( _, v ) -> v > 0)

        midH =
            List.map (\n -> ( n, Basics.max (sumBy second cfg.leftFlows n.id) (sumBy second cfg.rightFlows n.id) )) cfg.mid |> List.filter (\( _, v ) -> v > 0)

        gap =
            5

        colSum l =
            List.sum (List.map Tuple.second l)

        avail l =
            cfg.h - 10 - gap * toFloat (List.length l)

        k =
            [ ( colSum leftH, avail leftH ), ( colSum rightH, avail rightH ), ( colSum midH, avail midH ) ]
                |> List.filter (\( s, _ ) -> s > 0)
                |> List.map (\( s, a ) -> a / s)
                |> List.minimum
                |> Maybe.withDefault 1

        place l =
            l
                |> List.foldl (\( n, v ) ( acc, y ) -> ( Dict.insert n.id ( y, v * k ) acc, y + v * k + gap )) ( Dict.empty, 5 )
                |> Tuple.first

        lp =
            place leftH

        mp =
            place midH

        rp =
            place rightH

        nodeW =
            9

        xL =
            cfg.w * 0.22

        xM =
            cfg.w / 2 - nodeW / 2

        xR =
            cfg.w * 0.78 - nodeW

        band color title_ ( x0, y0, x1 ) ( y1, th ) =
            let
                mx =
                    (x0 + x1) / 2

                d =
                    "M"
                        ++ f x0
                        ++ ","
                        ++ f y0
                        ++ " C"
                        ++ f mx
                        ++ ","
                        ++ f y0
                        ++ " "
                        ++ f mx
                        ++ ","
                        ++ f y1
                        ++ " "
                        ++ f x1
                        ++ ","
                        ++ f y1
                        ++ " L"
                        ++ f x1
                        ++ ","
                        ++ f (y1 + th)
                        ++ " C"
                        ++ f mx
                        ++ ","
                        ++ f (y1 + th)
                        ++ " "
                        ++ f mx
                        ++ ","
                        ++ f (y0 + th)
                        ++ " "
                        ++ f x0
                        ++ ","
                        ++ f (y0 + th)
                        ++ " Z"
            in
            Svg.path [ SA.d d, SA.fill color, SA.class "band" ] [ Svg.title [] [ Svg.text title_ ] ]

        -- flows from one side, tracking offsets on both ends
        bands flows srcPos srcX dstX srcNodes isLeft =
            flows
                |> List.sortBy (\( a, b, _ ) -> ( Dict.get a srcPos |> Maybe.map Tuple.first |> Maybe.withDefault 0, Dict.get b mp |> Maybe.map Tuple.first |> Maybe.withDefault 0 ))
                |> List.foldl
                    (\( a, b, v ) ( acc, so, mo ) ->
                        case ( Dict.get a srcPos, Dict.get b mp ) of
                            ( Just ( sy, _ ), Just ( my, _ ) ) ->
                                let
                                    th =
                                        sc v * k

                                    sOff =
                                        Dict.get a so |> Maybe.withDefault 0

                                    mOff =
                                        Dict.get b mo |> Maybe.withDefault 0

                                    color =
                                        srcNodes |> List.filter (\n -> n.id == a) |> List.head |> Maybe.map .color |> Maybe.withDefault otherColor

                                    lab =
                                        (srcNodes |> List.filter (\n -> n.id == a) |> List.head |> Maybe.map .label |> Maybe.withDefault a)
                                            ++ " → "
                                            ++ (cfg.mid |> List.filter (\n -> n.id == b) |> List.head |> Maybe.map .label |> Maybe.withDefault b)
                                            ++ ": "
                                            ++ money v

                                    shape =
                                        if isLeft then
                                            band color lab ( srcX, sy + sOff, dstX ) ( my + mOff, th )

                                        else
                                            band color lab ( dstX, my + mOff, srcX ) ( sy + sOff, th )
                                in
                                ( shape :: acc
                                , Dict.insert a (sOff + th) so
                                , Dict.insert b (mOff + th) mo
                                )

                            _ ->
                                ( acc, so, mo )
                    )
                    ( [], Dict.empty, Dict.empty )
                |> (\( acc, _, _ ) -> acc)

        -- labels never overlap: push each one down to at least 12px below
        -- the previous, then grow the drawing to fit
        spread pl nodes =
            nodes
                |> List.filterMap (\( n, _ ) -> Dict.get n.id pl |> Maybe.map (\( y, hh ) -> ( n.id, y + hh / 2 + 3.5 )))
                |> List.sortBy Tuple.second
                |> List.foldl
                    (\( id, want ) ( acc, prev ) ->
                        let
                            y =
                                Basics.max want (prev + 12)
                        in
                        ( Dict.insert id y acc, y )
                    )
                    ( Dict.empty, -100 )
                |> Tuple.first

        lLab =
            spread lp leftH

        rLab =
            spread rp rightH

        mLab =
            spread mp midH

        lastY d =
            Dict.values d |> List.maximum |> Maybe.withDefault 0

        noteY0 =
            if Dict.isEmpty lLab then
                14

            else
                lastY lLab + 22

        noteH =
            if List.isEmpty cfg.leftNote then
                0

            else
                noteY0 + 12 * toFloat (List.length cfg.leftNote)

        height =
            List.maximum [ cfg.h, lastY lLab + 8, lastY rLab + 8, lastY mLab + 8, noteH + 6 ] |> Maybe.withDefault cfg.h

        nodeRects pl labs x anchor lx nodes =
            nodes
                |> List.filterMap
                    (\( n, _ ) ->
                        Dict.get n.id pl
                            |> Maybe.map
                                (\( y, hh ) ->
                                    let
                                        ly =
                                            Dict.get n.id labs |> Maybe.withDefault (y + hh / 2 + 3.5)

                                        leader =
                                            if abs (ly - 3.5 - (y + hh / 2)) > 3 then
                                                Svg.line [ SA.x1 (f (if anchor == "end" then x - 1 else x + nodeW + 1)), SA.y1 (f (y + hh / 2)), SA.x2 (f (if anchor == "end" then lx + 2 else lx - 2)), SA.y2 (f (ly - 3.5)), SA.class "sleader" ] []

                                            else
                                                Svg.text ""
                                    in
                                    Svg.g [ SE.onClick (GoTo n.href), SA.class "snode" ]
                                        [ Svg.title [] [ Svg.text (n.label ++ " · " ++ money (nodeTotal n.id)) ]
                                        , Svg.rect [ SA.x (f x), SA.y (f y), SA.width (f nodeW), SA.height (f (Basics.max 1.5 hh)), SA.fill n.color ] []
                                        , leader
                                        , Svg.text_ [ SA.x (f lx), SA.y (f ly), SA.textAnchor anchor, SA.class "slbl" ] [ Svg.text (clip 40 n.label ++ " " ++ money (nodeTotal n.id)) ]
                                        ]
                                )
                    )

        nodeTotal id =
            (cfg.leftFlows ++ cfg.rightFlows) |> List.filter (\( a, _, _ ) -> a == id) |> List.map (\( _, _, v ) -> v) |> List.sum

        midSum id side =
            (if side == "l" then
                cfg.leftFlows

             else
                cfg.rightFlows
            )
                |> List.filter (\( _, b, _ ) -> b == id)
                |> List.map (\( _, _, v ) -> v)
                |> List.sum
    in
    Svg.svg [ SA.viewBox ("0 0 " ++ f cfg.w ++ " " ++ f height), SA.class "chart sankey" ]
        (bands cfg.leftFlows lp (xL + nodeW) xM cfg.left True
            ++ bands cfg.rightFlows rp xR (xM + nodeW) cfg.right False
            ++ nodeRects lp lLab xL "end" (xL - 6) leftH
            ++ nodeRects rp rLab xR "start" (xR + nodeW + 6) rightH
            ++ List.indexedMap
                (\i line ->
                    Svg.text_ [ SA.x (f (xL + nodeW)), SA.y (f (noteY0 + 12 * toFloat i)), SA.textAnchor "end", SA.class (if i == 0 then "snote hd" else "snote") ] [ Svg.text line ]
                )
                cfg.leftNote
            ++ (midH
                    |> List.filterMap
                        (\( n, _ ) ->
                            Dict.get n.id mp
                                |> Maybe.map
                                    (\( y, hh ) ->
                                        let
                                            ly =
                                                Dict.get n.id mLab |> Maybe.withDefault (y + hh / 2 + 3.5)
                                        in
                                        Svg.g [ SE.onClick (GoTo n.href), SA.class "snode" ]
                                            [ Svg.title [] [ Svg.text (n.label ++ " · from funders " ++ money (midSum n.id "l") ++ " · federal " ++ money (midSum n.id "r")) ]
                                            , Svg.rect [ SA.x (f xM), SA.y (f y), SA.width (f nodeW), SA.height (f (Basics.max 1.5 hh)), SA.fill n.color ] []
                                            , Svg.text_ [ SA.x (f (xM + nodeW / 2)), SA.y (f ly), SA.textAnchor "middle", SA.class "slbl mid" ] [ Svg.text (clip 30 n.label) ]
                                            ]
                                    )
                        )
               )
        )


funderKindColor : String -> String
funderKindColor k =
    let
        l =
            String.toLower k
    in
    if String.contains "foundation" l || String.contains "philanth" l then
        nthColor 2

    else if String.contains "corp" l || String.contains "company" l then
        nthColor 1

    else if String.contains "foreign" l || String.contains "gov" l then
        nthColor 4

    else if String.contains "individual" l then
        nthColor 6

    else
        nthColor 3


agencyColor : String -> String
agencyColor k =
    case k of
        "USAID" ->
            "#338ced"

        "State Dept" ->
            "#9887ef"

        _ ->
            "#7d8590"


{-| USAID / State / Other federal for an org (Money.federal), in that order.
-}
agencyTotals : Enriched.OrgE -> List ( String, Float )
agencyTotals e =
    case Money.federal e of
        Just sp ->
            [ ( "USAID", sp.usaid ), ( "State Dept", sp.state ), ( "Other federal", sp.other ) ]

        Nothing ->
            []


{-| Sankey of funders -> orgs <- federal agencies, over the given orgs.
-}
orgFlow : Model -> Entities -> List String -> Bool -> Float -> Html Msg
orgFlow model ents orgIds sqrtScale h =
    case model.eOrgs of
        Have eo ->
            let
                withData =
                    orgIds |> List.filterMap (\o -> Dict.get o eo |> Maybe.map (\e -> ( o, e )))

                single =
                    List.length orgIds == 1

                parts =
                    List.map (\( o, e ) -> ( o, flowParts e )) withData

                -- one funder name can recur across orgs; aggregates ("Corporations
                -- (aggregate)") are per-org buckets, so keep those apart
                funderKey fu o =
                    if isAggregate fu.name then
                        fu.name ++ "@" ++ o

                    else
                        Money.funderKey fu

                funderLabel fu o =
                    if isAggregate fu.name && not single then
                        shortAgg fu.name ++ " · " ++ orgName ents o

                    else
                        fu.name

                leftFlowsAll =
                    parts
                        |> List.concatMap
                            (\( o, pt ) ->
                                List.filterMap
                                    (\fu -> fu.amount |> Maybe.map (\amt -> ( ( funderKey fu o, o ), amt, ( fu.kind, funderLabel fu o ) )))
                                    pt.private
                            )
                        |> List.filter (\( _, amt, _ ) -> amt > 0)
                        -- one figure per (funder, org): two sources quoting the
                        -- same grant are not added together
                        |> List.foldl
                            (\( k, amt, km ) acc ->
                                Dict.update k
                                    (\m ->
                                        case m of
                                            Just ( a0, km0 ) ->
                                                if amt > a0 then
                                                    Just ( amt, km )

                                                else
                                                    Just ( a0, km0 )

                                            Nothing ->
                                                Just ( amt, km )
                                    )
                                    acc
                            )
                            Dict.empty
                        |> Dict.toList
                        |> List.map (\( k, ( amt, km ) ) -> ( k, amt, km ))

                cap =
                    if single then
                        14

                    else
                        22

                topFunders =
                    leftFlowsAll
                        |> List.foldl (\( ( fn, _ ), amt, _ ) -> Dict.update fn (\m -> Just (amt + Maybe.withDefault 0 m))) Dict.empty
                        |> Dict.toList
                        |> List.sortBy (Tuple.second >> negate)
                        |> List.take cap
                        |> List.map Tuple.first
                        |> Set.fromList

                funderId name =
                    if Set.member name topFunders then
                        name

                    else
                        "~other"

                leftFlows =
                    leftFlowsAll
                        |> List.foldl (\( ( fn, o ), amt, _ ) -> Dict.update ( funderId fn, o ) (\m -> Just (amt + Maybe.withDefault 0 m))) Dict.empty
                        |> Dict.toList
                        |> List.map (\( ( a, b ), v ) -> ( a, b, v ))

                meta =
                    leftFlowsAll |> List.map (\( ( fn, _ ), _, km ) -> ( fn, km )) |> Dict.fromList

                left =
                    (Set.toList topFunders
                        |> List.sortBy (\fn -> leftFlows |> List.filter (\( a, _, _ ) -> a == fn) |> List.map (\( _, _, v ) -> v) |> List.sum |> negate)
                        |> List.map
                            (\fn ->
                                let
                                    ( kd, lbl ) =
                                        Dict.get fn meta |> Maybe.withDefault ( "", fn )
                                in
                                FlowNode fn lbl (funderHref ents fn) (funderKindColor kd)
                            )
                    )
                        ++ [ FlowNode "~other" "Other funders" "/#/flow" otherColor ]

                undisclosed =
                    parts |> List.concatMap (\( _, pt ) -> pt.undisclosed)

                leftNote =
                    if List.isEmpty undisclosed then
                        if List.isEmpty leftFlows then
                            [ "no private funders on record" ]

                        else
                            []

                    else
                        ((if List.isEmpty leftFlows then
                            "named, but no $ amount parsed:"

                          else
                            "also named, no $ amount parsed:"
                         )
                            :: (undisclosed |> uniqL |> List.take 8 |> List.map (clip 44))
                        )
                            ++ (if List.length (uniqL undisclosed) > 8 then
                                    [ "+" ++ String.fromInt (List.length (uniqL undisclosed) - 8) ++ " more" ]

                                else
                                    []
                               )

                rightFlows =
                    parts
                        |> List.concatMap (\( o, pt ) -> pt.federal |> List.filter (\( _, v ) -> v > 0) |> List.map (\( ag, v ) -> ( ag, o, v )))

                right =
                    rightFlows |> List.map (\( ag, _, _ ) -> ag) |> uniqL |> List.map (\ag -> FlowNode ag ag "/#/flow" (agencyColor ag))

                mid =
                    withData |> List.map (\( o, _ ) -> FlowNode o (orgName ents o) (orgHref ents o) (catColor (orgCat ents o)))
            in
            if List.isEmpty leftFlows && List.isEmpty rightFlows then
                empty "No funder or federal-award amounts recorded for these organizations yet."

            else
                div []
                    [ div [ class "sankey-w xs" ]
                        [ sankey
                        { w = 1500
                        , h = h
                        , left = left
                        , mid = mid
                        , right = right
                        , leftFlows = leftFlows
                        , rightFlows = rightFlows
                        , sqrtScale = sqrtScale
                        , leftNote = leftNote
                        }
                        ]
                    , if model.mobile then
                        xsHint

                      else
                        text ""
                    , div [ class "legend" ]
                        [ span [] [ swatch (nthColor 2), text "Foundation" ]
                        , span [] [ swatch (nthColor 1), text "Corporate" ]
                        , span [] [ swatch (nthColor 4), text "Foreign gov't" ]
                        , span [] [ swatch (nthColor 6), text "Individual" ]
                        , span [] [ swatch (nthColor 3), text "Other / unknown" ]
                        , span [] [ swatch (agencyColor "USAID"), text "USAID" ]
                        , span [] [ swatch (agencyColor "State Dept"), text "State" ]
                        , span [] [ swatch (agencyColor "Other federal"), text "Other federal" ]
                        , span [ class "muted" ]
                            [ text
                                ((if sqrtScale then
                                    "band width ∝ √amount"

                                  else
                                    "band width ∝ amount"
                                 )
                                    ++ " · left: private & foreign funding (amount_usd, else the first $ figure in the source note; owners, endowments and debt excluded) · right: federal prime awards (USAspending) as USAID / State / Other federal, or reported federal grants where USAspending has none"
                                )
                            ]
                        ]
                    ]

        other ->
            awaiting "data/enriched/orgs.json" other


{-| Split an org's money into private funders (left), federal money by
agency (right), and funders named without a usable dollar amount.
Federal-agency funder rows are already counted by USAspending awards, so
they only feed the right side when the org has no award data. Owners,
endowments and debt are not funding and appear nowhere.
-}
flowParts : Enriched.OrgE -> { private : List Enriched.Funder, federal : List ( String, Float ), undisclosed : List String, parent : Bool }
flowParts e =
    let
        awardsBy =
            agencyTotals e |> List.filter (\( _, v ) -> v > 0)

        hasAwards =
            not (List.isEmpty awardsBy) || Money.parentScoped e
    in
    { private = Money.privateFunders e |> List.filter (\fu -> fu.amount /= Nothing)
    , federal =
        if Money.parentScoped e then
            []

        else if List.isEmpty awardsBy then
            Money.reportedFederal e

        else
            awardsBy
    , undisclosed =
        e.funders
            |> List.filter (\fu -> fu.amount == Nothing && not (Money.notFunding fu.kind) && not (Money.isFederalFunder fu && hasAwards))
            |> List.map .name
    , parent = Money.parentScoped e
    }


isAggregate : String -> Bool
isAggregate n =
    let
        l =
            String.toLower n
    in
    String.contains "aggregate" l || String.startsWith "other" l || String.startsWith "private" l || String.startsWith "nonfederal" l || String.startsWith "non-" l || String.startsWith "undisclosed" l


shortAgg : String -> String
shortAgg n =
    n |> String.replace " (aggregate)" "" |> String.replace "(aggregate)" "" |> String.trim


funderHref : Entities -> String -> String
funderHref ents fn =
    case Ui.resolveOrg ents (String.split "@" fn |> List.head |> Maybe.withDefault fn) of
        Just o ->
            orgHref ents o.id

        Nothing ->
            "/#/flow"


viewFlow : Model -> Entities -> Q -> Html Msg
viewFlow model ents q =
    let
        linear =
            qget "scale" q == "linear"

        rankAll =
            qget "rank" q == "all"

        orZero v =
            if v == 0 then
                "—"

            else
                money v

        fedTotal e =
            Money.federal e |> Maybe.map .total |> Maybe.withDefault 0

        reported e =
            if Money.federal e == Nothing && not (Money.parentScoped e) then
                Money.reportedFederal e |> List.map Tuple.second |> List.sum

            else
                0

        rankValue e =
            fedTotal e
                + reported e
                + (if rankAll then
                    Money.privateTotal e

                   else
                    0
                  )

        orgIds =
            case model.eOrgs of
                Have eo ->
                    eo
                        |> Dict.toList
                        |> List.filter (\( o, _ ) -> Dict.member o ents.orgs)
                        |> List.map (\( o, e ) -> ( o, rankValue e ))
                        |> List.filter (\( _, v ) -> v > 0)
                        |> List.sortBy (Tuple.second >> negate)
                        |> List.take (qget "n" q |> String.toInt |> Maybe.withDefault 18)
                        |> List.map Tuple.first

                _ ->
                    []

        qWith k v =
            withQ "/#/flow" (Dict.insert k v q)

        cell pick e =
            Money.federalCell money pick (Just e)

        rows =
            case model.eOrgs of
                Have eo ->
                    orgIds
                        |> List.filterMap
                            (\o ->
                                Dict.get o eo
                                    |> Maybe.map
                                        (\e ->
                                            let
                                                pt =
                                                    flowParts e

                                                rep =
                                                    reported e
                                            in
                                            tr []
                                                [ td [] [ orgChipId ents o ]
                                                , tdn [ text (Money.quiet (cell .usaid e)) ]
                                                , tdn [ text (Money.quiet (cell .state e)) ]
                                                , tdn [ text (Money.quiet (cell .other e)) ]
                                                , tdn
                                                    [ strong []
                                                        [ text
                                                            (if rep > 0 then
                                                                money rep ++ " reported"

                                                             else
                                                                cell .total e
                                                            )
                                                        ]
                                                    ]
                                                , tdn [ text (orZero (Money.privateTotal e)) ]
                                                , tdn [ text (String.fromInt (List.length pt.undisclosed)) ]
                                                , tdn [ numLink (docsHref { emptyFilters | org = o }) (String.fromInt (Dict.get o ents.orgs |> Maybe.map (.docs >> List.length) |> Maybe.withDefault 0)) ]
                                                , td [] [ e.awards |> Maybe.map (.source >> srcRef) |> Maybe.withDefault (text "") ]
                                                ]
                                        )
                            )

                _ ->
                    []
    in
    div [ class "page" ]
        [ div [ class "pagehead" ]
            [ h1 [] [ text "Money flow" ]
            , span [ class "pagesub" ] [ text "Private funders (left) → organizations in the archive (middle) ← federal prime awards (right). Federal = USAID + State + Other federal, the same figures as #/orgs and each org page." ]
            ]
        , div [ class "controls" ]
            [ div [ class "seg-group" ]
                [ segLink (qWith "scale" "") (not linear) "√ scale"
                , segLink (qWith "scale" "linear") linear "Linear"
                ]
            , div [ class "seg-group" ]
                [ segLink (qWith "n" "10") (qget "n" q == "10") "Top 10"
                , segLink (qWith "n" "") (qget "n" q == "") "Top 18"
                , segLink (qWith "n" "30") (qget "n" q == "30") "Top 30"
                ]
            , div [ class "seg-group" ]
                [ segLink (qWith "rank" "") (not rankAll) "Rank: federal total"
                , segLink (qWith "rank" "all") rankAll "Rank: federal + private funding"
                ]
            , span [ class "muted small" ] [ text "owners/parents, endowments and debt are not funding and are never summed · federal-agency funder rows are not added on top of awards · orgs whose awards sit on a parent say \"see parent\" · sub-awards are not in USAspending" ]
            ]
        , panel "flush" "FLOW" "Funders → org ← federal awards" [ span [ class "prov" ] [ text "orgs.json" ] ]
            [ orgFlow model ents orgIds (not linear) 820 ]
        , panel "flush" "TBL" "The same numbers" [ span [ class "hint" ] [ text "federal total = USAID + State + Other federal" ] ]
            [ if List.isEmpty rows then
                awaiting "data/enriched/orgs.json" model.eOrgs

              else
                tbl [ tht "Org", thn "USAID", thn "State", thn "Other federal", thn "Federal total", thn "Private funding", thn "Undisclosed", thn "Docs", tht "" ] rows
            ]
        ]
