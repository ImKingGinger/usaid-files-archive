module Ui exposing (..)

{-| View helpers shared by every page: formatting, chips, panels, the
activity chart, timelines, lookups and notes.
-}

import Analysis
import Chart
import Data exposing (Described, Doc, Entities, Org, Person)
import Dict exposing (Dict)
import Enriched
import Html exposing (..)
import Html.Attributes exposing (..)
import Html.Events exposing (..)
import Lookups
import Notes
import Set
import Svg
import Svg.Attributes as SA
import Svg.Events as SE
import Types exposing (..)
import Url



-- FORMATTING


orDash : String -> String
orDash s =
    if s == "" then
        "undated"

    else
        s


monthName : Int -> String
monthName m =
    [ "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" ]
        |> List.drop (m - 1)
        |> List.head
        |> Maybe.withDefault "?"


{-| "2022-06-13" -> "Jun 13, 2022"; "2022-08" -> "Aug 2022".
-}
prettyDate : String -> String
prettyDate d =
    case String.split "-" (String.left 10 d) of
        [ y, m, day ] ->
            monthName (String.toInt m |> Maybe.withDefault 0) ++ " " ++ String.fromInt (String.toInt day |> Maybe.withDefault 0) ++ ", " ++ y

        [ y, m ] ->
            monthName (String.toInt m |> Maybe.withDefault 0) ++ " " ++ y

        [ y ] ->
            if String.length y == 4 then
                y

            else
                "undated"

        _ ->
            "undated"


{-| "2022-06" -> "Jun '22"
-}
shortMonth : String -> String
shortMonth m =
    case String.split "-" m of
        y :: mm :: _ ->
            monthName (String.toInt mm |> Maybe.withDefault 0) ++ " '" ++ String.right 2 y

        _ ->
            m


plural : Int -> String -> String
plural n word =
    String.fromInt n
        ++ " "
        ++ (if n == 1 then
                word

            else if word == "person" then
                "people"

            else
                word ++ "s"
           )


clip : Int -> String -> String
clip n s =
    if String.length s > n then
        String.left (n - 1) s ++ "…"

    else
        s


fixed : Int -> Float -> String
fixed digits x =
    let
        p =
            10 ^ toFloat digits

        r =
            toFloat (round (x * p)) / p

        s =
            String.fromFloat r
    in
    if digits == 0 then
        s

    else if String.contains "." s then
        s ++ String.repeat (digits - (String.length s - (Maybe.withDefault 0 (List.head (String.indexes "." s)) + 1))) "0"

    else
        s ++ "." ++ String.repeat digits "0"


thousands : Int -> String
thousands n =
    let
        s =
            String.fromInt (abs n)

        go str =
            if String.length str <= 3 then
                str

            else
                go (String.dropRight 3 str) ++ "," ++ String.right 3 str
    in
    (if n < 0 then
        "-"

     else
        ""
    )
        ++ go s


money : Float -> String
money x =
    let
        a =
            abs x

        sign =
            if x < 0 then
                "-$"

            else
                "$"
    in
    if a >= 1.0e9 then
        sign ++ fixed 2 (a / 1.0e9) ++ "B"

    else if a >= 1.0e6 then
        sign ++ fixed 1 (a / 1.0e6) ++ "M"

    else if a >= 1.0e3 then
        sign ++ fixed 0 (a / 1.0e3) ++ "K"

    else
        sign ++ fixed 0 a


moneyM : Maybe Float -> String
moneyM =
    Maybe.map money >> Maybe.withDefault "—"


num : Float -> String
num x =
    if toFloat (round x) == x then
        thousands (round x)

    else
        fixed 2 x



-- DATA HELPERS


textOf : Model -> String -> String
textOf model id =
    case model.texts of
        Loaded t ->
            Dict.get id t |> Maybe.withDefault ""

        _ ->
            ""


contextFor : Model -> String -> String -> List String
contextFor model key docId =
    case model.contexts of
        Loaded c ->
            Dict.get key c |> Maybe.andThen (Dict.get docId) |> Maybe.withDefault []

        _ ->
            []


docsFor : Model -> List String -> List Doc
docsFor model ids =
    List.filterMap (\id -> Dict.get id model.docIndex) ids


dateSpan : List Doc -> Maybe ( String, String )
dateSpan docs =
    let
        dates =
            docs |> List.map .date |> List.filter ((/=) "") |> List.sort
    in
    case ( List.head dates, List.head (List.reverse dates) ) of
        ( Just first, Just last ) ->
            Just ( first, last )

        _ ->
            Nothing


sortDocs : String -> List Doc -> List Doc
sortDocs s docs =
    let
        undatedLast d =
            if d.date == "" then
                1

            else
                0
    in
    case s of
        "date-asc" ->
            List.sortBy (\d -> ( undatedLast d, d.date )) docs

        "title" ->
            List.sortBy (.title >> String.toLower) docs

        "pages" ->
            List.sortBy (.pages >> negate) docs

        _ ->
            List.sortWith (\x y -> compare ( undatedLast x, y.date ) ( undatedLast y, x.date )) docs


docCount : Person -> Int
docCount person =
    List.length person.headerDocs + List.length person.mentionDocs


{-| Look a person up by id, or by exact / case-insensitive name.
-}
resolvePerson : Model -> Entities -> String -> Maybe Person
resolvePerson model ents key =
    case Dict.get key ents.people of
        Just p ->
            Just p

        Nothing ->
            Dict.get (String.toLower (String.trim key)) model.personByName
                |> Maybe.andThen (\pid -> Dict.get pid ents.people)


resolveOrg : Entities -> String -> Maybe Org
resolveOrg ents key =
    case Dict.get key ents.orgs of
        Just o ->
            Just o

        Nothing ->
            let
                k =
                    String.toLower (String.trim key)
            in
            Dict.values ents.orgs
                |> List.filter (\o -> String.toLower o.name == k || String.toLower (Lookups.searchName o.name) == k)
                |> List.head


enrichedOrg : Model -> String -> Maybe Enriched.OrgE
enrichedOrg model oid =
    optToMaybe model.eOrgs |> Maybe.andThen (Dict.get oid)


enrichedPerson : Model -> String -> Maybe Enriched.PersonE
enrichedPerson model name =
    optToMaybe model.ePeople |> Maybe.andThen (Dict.get name)


findingsList : Model -> List Enriched.Finding
findingsList model =
    optToMaybe model.findings |> Maybe.withDefault []


months : Model -> List String
months model =
    let
        last =
            case model.docs of
                Loaded ds ->
                    ds |> List.map (.date >> String.left 7) |> List.filter (\m -> m >= "2020-01" && String.length m == 7) |> List.maximum |> Maybe.withDefault "2025-01"

                _ ->
                    "2025-01"
    in
    Analysis.monthsSpan "2020-01" last



-- TEXT


{-| Render a snippet whose match is wrapped in [[ ]].
-}
snippetHtml : String -> List (Html msg)
snippetHtml s =
    String.split "[[" s
        |> List.indexedMap
            (\idx part ->
                if idx == 0 then
                    [ text part ]

                else
                    case String.split "]]" part of
                        hit :: rest ->
                            [ mark [] [ text hit ], text (String.join "]]" rest) ]

                        [] ->
                            []
            )
        |> List.concat


highlightText : String -> String -> List (Html msg)
highlightText q s =
    let
        ql =
            String.toLower (String.trim q)

        n =
            String.length ql

        go pos idxs acc =
            case idxs of
                [] ->
                    List.reverse (text (String.dropLeft pos s) :: acc)

                idx :: rest ->
                    if idx < pos then
                        go pos rest acc

                    else
                        go (idx + n) rest (mark [] [ text (String.slice idx (idx + n) s) ] :: text (String.slice pos idx s) :: acc)
    in
    if n < 2 then
        [ text s ]

    else
        go 0 (String.indexes ql (String.toLower s)) []


snippet : String -> Maybe String -> String -> Maybe String
snippet q mLower orig =
    case mLower |> Maybe.map (String.indexes q) of
        Just (idx :: _) ->
            Just ("…" ++ (String.slice (Basics.max 0 (idx - 70)) (idx + String.length q + 90) orig |> String.words |> String.join " ") ++ "…")

        _ ->
            Nothing



-- COLOR


catColor : String -> String
catColor c =
    case c of
        "usg" ->
            "#338ced"

        "big-tech" ->
            "#eb6263"

        "ngo" ->
            "#00a888"

        "contractor" ->
            "#d28e05"

        "academic" ->
            "#9887ef"

        "foreign-gov" ->
            "#e24d8b"

        "multilateral" ->
            "#0aac23"

        "media" ->
            "#e76624"

        "philanthropy" ->
            "#c9b48a"

        _ ->
            "#7d8590"


seriesColors : List String
seriesColors =
    [ "#338ced", "#e76624", "#00a888", "#d28e05", "#e24d8b", "#0aac23", "#9887ef", "#eb6263" ]


otherColor : String
otherColor =
    "#4d5560"


nthColor : Int -> String
nthColor i =
    seriesColors |> List.drop i |> List.head |> Maybe.withDefault otherColor


typeOrder : List String
typeOrder =
    [ "Email", "Document", "Presentation", "Briefing", "Chat log", "Report", "Meeting notes" ]


typeColor : String -> String
typeColor t =
    case List.filter (\( _, x ) -> x == t) (List.indexedMap Tuple.pair typeOrder) of
        ( i, _ ) :: _ ->
            nthColor i

        [] ->
            otherColor


orgCat : Entities -> String -> String
orgCat ents oid =
    Dict.get oid ents.orgs |> Maybe.map .category |> Maybe.withDefault "other"


personCat : Entities -> Person -> String
personCat ents p =
    Data.orgOf ents p |> Maybe.map .category |> Maybe.withDefault "none"


swatch : String -> Html msg
swatch color =
    span [ class "sw", style "background" color ] []


catLegend : Html msg
catLegend =
    div [ class "legend" ]
        (List.map
            (\c -> span [] [ swatch (catColor c), text (Data.categoryLabel c) ])
            [ "usg", "big-tech", "ngo", "contractor", "academic", "foreign-gov", "multilateral", "media", "philanthropy", "other" ]
        )



-- CHIPS


personChip : Entities -> Person -> Html msg
personChip ents person =
    a [ href (personHref ents person.id), class "chip", title (Data.orgOf ents person |> Maybe.map .name |> Maybe.withDefault "org unknown") ]
        [ swatch (catColor (personCat ents person)), text person.name ]


orgChip : Entities -> Org -> Html msg
orgChip ents o =
    a [ href (orgHref ents o.id), class "chip", title (Data.categoryLabel o.category) ] [ swatch (catColor o.category), text o.name ]


orgChipId : Entities -> String -> Html msg
orgChipId ents oid =
    case Dict.get oid ents.orgs of
        Just o ->
            orgChip ents o

        Nothing ->
            span [ class "chip" ] [ text oid ]


personChipId : Model -> Entities -> String -> Html msg
personChipId model ents pid =
    case resolvePerson model ents pid of
        Just p ->
            personChip ents p

        Nothing ->
            span [ class "chip ghost" ] [ text pid ]


orgName : Entities -> String -> String
orgName ents oid =
    Dict.get oid ents.orgs |> Maybe.map .name |> Maybe.withDefault oid


personName : Entities -> String -> String
personName ents pid =
    Dict.get pid ents.people |> Maybe.map .name |> Maybe.withDefault pid


{-| The job titles worth showing: repeated ones, or a couple of one-offs.
-}
shownRoles : Person -> List Described
shownRoles person =
    let
        strong_ =
            List.filter (\r -> r.count >= 2) person.roles
    in
    if List.isEmpty strong_ then
        List.take 2 person.roles

    else
        List.take 4 strong_


mainTitle : Person -> Maybe String
mainTitle person =
    shownRoles person |> List.head |> Maybe.map .text


personLine : Entities -> Person -> Html msg
personLine ents person =
    span [ class "person-line" ]
        [ personChip ents person
        , case mainTitle person of
            Just t ->
                span [ class "role" ] [ text t ]

            Nothing ->
                text ""
        ]


tag : String -> Html msg
tag t =
    span [ class "tag" ] [ text t ]



-- STRUCTURE


{-| A terminal panel: mnemonic code, title, header extras, body.
-}
panel : String -> String -> String -> List (Html msg) -> List (Html msg) -> Html msg
panel cls code title_ extras body =
    section [ class ("pnl " ++ cls) ]
        [ div [ class "pnl-h" ]
            [ span [ class "pnl-code" ] [ text code ]
            , h3 [] [ text title_ ]
            , div [ class "pnl-x" ] extras
            ]
        , div [ class "pnl-b" ] body
        ]


{-| "Swipe sideways" under a drawing that scrolls inside its panel on phones.
-}
xsHint : Html msg
xsHint =
    div [ class "xs-hint" ] [ text "◂ swipe sideways for more ▸" ]


{-| A collapsible section for phones: mnemonic code, title and a one-line
summary that stays visible when closed.
-}
fold : String -> String -> String -> Bool -> List (Html msg) -> Html msg
fold code title_ summaryLine open_ body =
    details
        (class "fold"
            :: (if open_ then
                    [ attribute "open" "" ]

                else
                    []
               )
        )
        [ summary []
            [ span [ class "pnl-code" ] [ text code ]
            , span [ class "fold-t" ] [ text title_ ]
            , span [ class "fold-s" ] [ text summaryLine ]
            ]
        , div [ class "fold-b" ] body
        ]


{-| A panel on desktop; on phones a folded section with a summary line.
-}
panelM : Bool -> String -> String -> String -> ( String, String ) -> List (Html msg) -> List (Html msg) -> Html msg
panelM mobile cls code title_ ( shortTitle, summaryLine ) extras body =
    if mobile then
        fold code shortTitle summaryLine False body

    else
        panel cls code title_ extras body


kpi : String -> String -> String -> Html msg
kpi label value href_ =
    if href_ == "" then
        div [ class "kpi" ] [ div [ class "kpi-v" ] [ text value ], div [ class "kpi-l" ] [ text label ] ]

    else
        a [ class "kpi", href href_ ] [ div [ class "kpi-v" ] [ text value ], div [ class "kpi-l" ] [ text label ] ]


{-| A KPI tile with a hover explanation.
-}
kpiT : String -> String -> String -> String -> Html msg
kpiT label value tip href_ =
    if href_ == "" then
        div [ class "kpi", title tip ] [ div [ class "kpi-v" ] [ text value ], div [ class "kpi-l" ] [ span [ class "tipl" ] [ text label ] ] ]

    else
        a [ class "kpi", href href_, title tip ] [ div [ class "kpi-v" ] [ text value ], div [ class "kpi-l" ] [ span [ class "tipl" ] [ text label ] ] ]


communityTip : Analysis.Community -> String
communityTip c =
    "Community of "
        ++ String.fromInt c.size
        ++ " people found by clustering who appears on message headers together. Named after its most central person and the orgs most over-represented in its documents (USAID is everywhere, so it is skipped)."


empty : String -> Html msg
empty msg =
    p [ class "empty" ] [ text msg ]


{-| Placeholder for a panel whose data file is not available.
-}
awaiting : String -> Opt a -> Html msg
awaiting file o =
    case o of
        Pending ->
            p [ class "empty" ] [ text ("Loading " ++ file ++ "…") ]

        Absent why ->
            p [ class "empty" ] [ text (file ++ " not available yet (" ++ why ++ "). This panel fills in when it is.") ]

        Have _ ->
            p [ class "empty" ] [ text ("Nothing in " ++ file ++ " for this.") ]


tbl : List (Html msg) -> List (Html msg) -> Html msg
tbl headers rows =
    div [ class "tw" ]
        [ table [ class "t" ]
            [ thead [] [ tr [] headers ]
            , tbody [] rows
            ]
        ]


thn : String -> Html msg
thn s =
    th [ class "n" ] [ text s ]


tht : String -> Html msg
tht s =
    th [] [ text s ]


tdn : List (Html msg) -> Html msg
tdn =
    td [ class "n" ]


numLink : String -> String -> Html msg
numLink href_ s =
    if href_ == "" then
        text s

    else
        a [ href href_, class "nl" ] [ text s ]


{-| A tiny "src" marker linking to the source of an enriched fact.
-}
srcRef : String -> Html msg
srcRef s =
    if String.startsWith "http" s then
        a [ href s, target "_blank", rel "noopener noreferrer", class "src", title s ] [ text "src" ]

    else if s /= "" then
        span [ class "src nolink", title s ] [ text "src" ]

    else
        span [ class "src none", title "No source given" ] [ text "n/s" ]


sourceList : List Enriched.Link -> Html msg
sourceList links =
    if List.isEmpty links then
        text ""

    else
        div [ class "srcs" ]
            (span [ class "k" ] [ text "SOURCES" ]
                :: List.indexedMap
                    (\i l ->
                        a [ href l.url, target "_blank", rel "noopener noreferrer", title l.url ]
                            [ text ("[" ++ String.fromInt (i + 1) ++ "] " ++ clip 70 (if l.label == "" then l.url else l.label)) ]
                    )
                    links
            )


sourceLink : String -> Html msg
sourceLink s =
    if String.startsWith "http" s then
        a [ href s, target "_blank", rel "noopener noreferrer" ] [ text "link ↗" ]

    else
        text s


segBtn : msg -> Bool -> String -> Html msg
segBtn msg on label =
    button [ classList [ ( "seg", True ), ( "on", on ) ], onClick msg ] [ text label ]


segLink : String -> Bool -> String -> Html msg
segLink href_ on label =
    a [ classList [ ( "seg", True ), ( "on", on ) ], href href_ ] [ text label ]



-- FINDINGS STATUS


statusLabel : String -> ( String, String )
statusLabel s =
    case Enriched.statusKey s of
        "replicated" ->
            ( "✓ REPLICATED", "st st-rep" )

        "partial" ->
            ( "◐ PARTIAL", "st st-part" )

        "not" ->
            ( "✕ NOT SUPPORTED", "st st-not" )

        "unverifiable" ->
            ( "? UNVERIFIABLE", "st st-unv" )

        "extended" ->
            ( "+ EXTENDED", "st st-ext" )

        _ ->
            ( String.toUpper s, "st" )


statusChip : String -> Html msg
statusChip s =
    let
        ( lbl, cls ) =
            statusLabel s
    in
    span [ class cls ] [ text lbl ]


statusKeys : List String
statusKeys =
    [ "replicated", "partial", "extended", "unverifiable", "not" ]



-- ACTIVITY (stacked monthly columns)


{-| Global top non-USAID orgs by document count (fixed color order).
-}
topOrgIds : Entities -> Int -> List String
topOrgIds ents n =
    ents.orgs
        |> Dict.values
        |> List.filter (\o -> o.id /= "usaid")
        |> List.sortBy (\o -> negate (List.length o.docs))
        |> List.take n
        |> List.map .id


{-| Monthly columns for a set of docs, stacked by doc type ("type") or by
the first top org each doc names ("org"); "" = a single series.
-}
activity : Model -> Entities -> String -> Filters -> List Doc -> Float -> Html Msg
activity model ents mode base docs h =
    if model.mobile then
        -- phones: a narrower drawing so it fits the screen at near 1:1 and
        -- its labels stay legible
        activityWith { w = 400, padL = 26, padR = 4 } model ents mode base docs (Basics.max 150 (h * 0.9))

    else
        activityWith { w = 760, padL = 34, padR = 4 } model ents mode base docs h


{-| Shift a "YYYY-MM" month by n months.
-}
addMonths : Int -> String -> String
addMonths n m =
    case String.split "-" m of
        y :: mm :: _ ->
            let
                idx =
                    (String.toInt y |> Maybe.withDefault 2020) * 12 + (String.toInt mm |> Maybe.withDefault 1) - 1 + n
            in
            String.fromInt (idx // 12) ++ "-" ++ String.padLeft 2 '0' (String.fromInt (modBy 12 idx + 1))

        _ ->
            m


{-| `activity` with explicit geometry, so the columns can line up with
another drawing (the swimlanes). With a from/to filter the x axis zooms to
the range plus six months either side and the range is shaded.
-}
activityWith : { w : Float, padL : Float, padR : Float } -> Model -> Entities -> String -> Filters -> List Doc -> Float -> Html Msg
activityWith geo model ents mode base docs h =
    let
        allMs =
            months model

        ms =
            if base.from == "" && base.to == "" then
                allMs

            else
                let
                    lo =
                        if base.from == "" then
                            List.head allMs |> Maybe.withDefault "2020-01"

                        else
                            addMonths -6 base.from

                    hi =
                        if base.to == "" then
                            List.reverse allMs |> List.head |> Maybe.withDefault base.from

                        else
                            addMonths 6 base.to
                in
                Analysis.monthsSpan lo hi

        narrow =
            List.length ms <= 36

        dated =
            List.filter (\d -> String.length d.date >= 7 && String.left 7 d.date >= "2020-01") docs

        firstM =
            List.head ms |> Maybe.withDefault "2020-01"

        tops =
            topOrgIds ents 7

        keyOf d =
            case mode of
                "type" ->
                    if List.member d.type_ typeOrder then
                        d.type_

                    else
                        "~other"

                "org" ->
                    tops |> List.filter (\o -> List.member o d.orgs) |> List.head |> Maybe.withDefault "~other"

                _ ->
                    "docs"

        counts =
            List.foldl
                (\d acc ->
                    Dict.update (keyOf d)
                        (\m -> Just (Dict.update (String.left 7 d.date) (\c -> Just (1 + Maybe.withDefault 0 c)) (Maybe.withDefault Dict.empty m)))
                        acc
                )
                Dict.empty
                dated

        keys =
            case mode of
                "type" ->
                    typeOrder ++ [ "~other" ]

                "org" ->
                    tops ++ [ "~other" ]

                _ ->
                    [ "docs" ]

        series =
            keys
                |> List.indexedMap
                    (\i k ->
                        { key = k
                        , label =
                            if k == "~other" then
                                "Other"

                            else if mode == "org" then
                                orgName ents k

                            else
                                k
                        , color =
                            if k == "~other" then
                                otherColor

                            else if mode == "" then
                                "#ffb000"

                            else
                                nthColor i
                        , values = Dict.get k counts |> Maybe.withDefault Dict.empty
                        }
                    )
                |> List.filter (\s -> not (Dict.isEmpty s.values))

        hrefFor k m =
            if k == "" || k == "~other" || k == "docs" then
                monthDocsHref base m

            else if mode == "type" then
                monthDocsHref { base | docType = k } m

            else
                monthDocsHref { base | org = k } m

        undated =
            List.length (List.filter (\d -> d.date == "") docs)

        earlier =
            List.length (List.filter (\d -> d.date /= "" && String.left 7 d.date < firstM) docs)
    in
    div [ class "act" ]
        [ Chart.stacked
            { w = geo.w
            , h = h
            , padL = geo.padL
            , padR = geo.padR
            , band =
                if base.from == "" && base.to == "" then
                    Nothing

                else
                    Just
                        ( if base.from == "" then
                            "0000"

                          else
                            base.from
                        , if base.to == "" then
                            "9999"

                          else
                            base.to
                        )
            , xs = ms
            , tick =
                \m ->
                    if narrow then
                        if List.member (String.right 2 m) [ "01", "04", "07", "10" ] then
                            Just (shortMonth m)

                        else
                            Nothing

                    else if String.endsWith "-01" m then
                        if model.mobile then
                            Just ("'" ++ String.slice 2 4 m)

                        else
                            Just (String.left 4 m)

                    else
                        Nothing
            , series = series
            , href = hrefFor
            , fmt = \v -> String.fromInt (round v)
            , xTitle = shortMonth
            , go = GoTo
            }
        , div [ class "legend" ]
            ((if mode == "" then
                []

              else
                List.map (\s -> span [] [ swatch s.color, text s.label ]) series
             )
                ++ [ span [ class "muted" ]
                        [ text
                            ((if undated > 0 then
                                String.fromInt undated ++ " undated"

                              else
                                ""
                             )
                                ++ (if earlier > 0 then
                                        " · " ++ String.fromInt earlier ++ " before " ++ shortMonth firstM

                                    else
                                        ""
                                   )
                            )
                        ]
                   ]
            )
        ]



-- TIMELINE


type alias TimelineEntry =
    { doc : Doc
    , badges : List String
    , quotes : List ( String, List String )
    }


viewTimeline : Model -> Entities -> String -> String -> List TimelineEntry -> Html Msg
viewTimeline model ents key emptyMsg entries =
    let
        sorted =
            entries
                |> List.sortBy
                    (\e ->
                        ( if e.doc.date == "" then
                            1

                          else
                            0
                        , e.doc.date
                        )
                    )

        limit =
            40

        shown =
            if model.prerendered || Set.member key model.showAll || model.cursor >= limit then
                sorted

            else
                List.take limit sorted

        hidden =
            List.length sorted - List.length shown

        loadingCtx =
            model.contexts == Loading
    in
    if List.isEmpty sorted then
        empty emptyMsg

    else
        div []
            [ ol [ class "tl" ]
                (List.indexedMap
                    (\i e ->
                        li [ id ("row-" ++ String.fromInt i), classList [ ( "cur", model.cursor == i ) ] ]
                            [ div [ class "tl-date" ] [ text (orDash e.doc.date) ]
                            , div [ class "tl-body" ]
                                [ div [ class "tl-head" ]
                                    (a [ href (docHref e.doc.id), class "tl-title" ] [ text e.doc.title ]
                                        :: span [ class "docid", title "Document id (cite this)" ] [ text e.doc.id ]
                                        :: tag e.doc.type_
                                        :: List.map (\bdg -> span [ class (badgeClass bdg) ] [ text bdg ]) e.badges
                                    )
                                , correspondents ents e.doc
                                , if List.all (Tuple.second >> List.isEmpty) e.quotes then
                                    if loadingCtx then
                                        text ""

                                    else
                                        div [ class "muted small" ] [ text "Header only; open the document to read it." ]

                                  else
                                    div [ class "quotes" ]
                                        (List.concatMap
                                            (\( label, qs_ ) ->
                                                List.map
                                                    (\s ->
                                                        blockquote []
                                                            ((if label /= "" then
                                                                [ span [ class "q-label" ] [ text label ] ]

                                                              else
                                                                []
                                                             )
                                                                ++ snippetHtml s
                                                            )
                                                    )
                                                    (List.take 2 qs_)
                                            )
                                            e.quotes
                                        )
                                ]
                            ]
                    )
                    shown
                )
            , if hidden > 0 then
                button [ class "more", onClick (ShowAll key) ] [ text ("Show " ++ String.fromInt hidden ++ " more") ]

              else
                text ""
            ]


correspondents : Entities -> Doc -> Html msg
correspondents ents d =
    let
        link pid =
            Dict.get pid ents.people |> Maybe.map (\x -> a [ href (personHref ents x.id) ] [ text x.name ])

        senders =
            List.filterMap link (List.take 2 d.from)

        rcptIds =
            List.filter (\x -> not (List.member x d.from)) d.to

        rcpts =
            List.filterMap link (List.take 3 rcptIds)

        more =
            List.length rcptIds - List.length rcpts
    in
    if List.isEmpty senders && List.isEmpty rcpts then
        text ""

    else
        div [ class "corr" ]
            (List.intersperse (text ", ") senders
                ++ [ span [ class "arrow" ] [ text " → " ] ]
                ++ List.intersperse (text ", ") rcpts
                ++ (if more > 0 then
                        [ span [ class "muted" ] [ text (" +" ++ String.fromInt more) ] ]

                    else
                        []
                   )
            )


badgeClass : String -> String
badgeClass bdg =
    if String.endsWith "sent" bdg || bdg == "sent by them" then
        "badge badge-sent"

    else if String.endsWith "received" bdg || bdg == "sent to them" then
        "badge badge-received"

    else if bdg == "named" then
        "badge badge-named"

    else
        "badge"



-- LOOKUPS + NOTES


lookupPanel : String -> String -> List Lookups.Link -> Html msg
lookupPanel code heading links =
    panel "s6" code
        heading
        []
        [ ul [ class "lookups" ]
            (List.map
                (\l -> li [] [ a [ href l.url, target "_blank", rel "noopener noreferrer" ] [ text (l.label ++ " ↗") ], span [ class "muted" ] [ text (" " ++ l.what) ] ])
                links
            )
        , p [ class "muted small" ] [ text "Open public databases in a new tab. Nothing is looked up automatically; matches are by name only, so confirm it's the same entity." ]
        ]


notesPanel : Model -> String -> Html Msg
notesPanel model key =
    let
        note =
            Dict.get key model.notes |> Maybe.withDefault Notes.emptyNote

        d =
            model.draft
    in
    panel "s6 notes" "NOTE"
        "Your notes & money trail"
        []
        [ textarea [ value note.text, onInput (SetNoteText key), placeholder "What you've found: roles, board seats, grants, questions to check…", rows 4 ] []
        , if List.isEmpty note.funders then
            p [ class "muted small" ] [ text "No funding sources recorded yet." ]

          else
            tbl [ tht "Funder", tht "Kind", tht "Amount", tht "Source", th [] [] ]
                (List.indexedMap
                    (\idx fu ->
                        tr []
                            [ td [] [ text fu.name ]
                            , td [] [ tag fu.kind ]
                            , td [] [ text fu.amount ]
                            , td [] [ sourceLink fu.source ]
                            , td [] [ button [ onClick (RemoveFunder key idx), class "x", title "Remove" ] [ text "×" ] ]
                            ]
                    )
                    note.funders
                )
        , div [ class "funder-form" ]
            [ input [ placeholder "Funder / money source", value d.name, onInput DraftName ] []
            , select [ onInput DraftKind ] (List.map (\k -> option [ value k, selected (k == d.kind) ] [ text k ]) Notes.kinds)
            , input [ placeholder "Amount / years", value d.amount, onInput DraftAmount ] []
            , input [ placeholder "Source URL", value d.source, onInput DraftSource ] []
            , button [ onClick (AddFunder key) ] [ text "Add" ]
            ]
        , if model.flash /= "" then
            p [ class "warn" ] [ text model.flash ]

          else
            text ""
        , p [ class "muted small" ] [ text "Saved in this browser. Export from the Money trail page (/money/) to back up or share." ]
        ]


crumbs : List ( String, String ) -> String -> Html msg
crumbs links current =
    div [ class "crumbs" ]
        (List.concatMap (\( h, l ) -> [ a [ href h ] [ text l ], span [ class "sep" ] [ text " / " ] ]) links
            ++ [ span [ class "here" ] [ text current ] ]
        )



-- SWIMLANES


type alias Lane =
    { id : String
    , label : String
    , color : String
    , href : String
    , docs : List Doc
    , cellHref : String -> String
    }


{-| One row per entity, one cell per month; cell size and brightness scale
with the number of documents. Click a cell for that month's documents.
-}
swimlanes : Model -> List Lane -> Html Msg
swimlanes model lanes =
    let
        ms =
            months model

        n =
            List.length ms

        labelW =
            150

        w =
            980

        rowH =
            17

        cw =
            (w - labelW - 8) / toFloat (Basics.max 1 n)

        h =
            toFloat (List.length lanes) * rowH + 18

        f =
            String.fromFloat

        idx =
            ms |> List.indexedMap (\i m -> ( m, i )) |> Dict.fromList

        countsOf lane =
            lane.docs
                |> List.filter (\d -> String.length d.date >= 7)
                |> List.foldl (\d -> Dict.update (String.left 7 d.date) (\c -> Just (1 + Maybe.withDefault 0 c))) Dict.empty

        allCounts =
            List.map countsOf lanes

        top =
            allCounts |> List.concatMap Dict.values |> List.maximum |> Maybe.withDefault 1 |> toFloat

        row r ( lane, counts ) =
            let
                y =
                    toFloat r * rowH
            in
            Svg.g [ SA.class "lane" ]
                (Svg.rect [ SA.x "0", SA.y (f y), SA.width (f w), SA.height (f rowH), SA.class (if modBy 2 r == 0 then "lane-bg" else "lane-bg2") ] []
                    :: Svg.g [ SE.onClick (GoTo lane.href), SA.class "lane-lbl" ]
                        [ Svg.rect [ SA.x "2", SA.y (f (y + 5)), SA.width "7", SA.height "7", SA.fill lane.color ] []
                        , Svg.text_ [ SA.x "14", SA.y (f (y + 12)), SA.class "axl lbl" ] [ Svg.text (clip 22 lane.label) ]
                        ]
                    :: (counts
                            |> Dict.toList
                            |> List.filterMap
                                (\( m, c ) ->
                                    Dict.get m idx
                                        |> Maybe.map
                                            (\i ->
                                                let
                                                    t =
                                                        sqrt (toFloat c / top)

                                                    sz =
                                                        Basics.max 3 (t * (rowH - 3))

                                                    cx =
                                                        labelW + toFloat i * cw + cw / 2
                                                in
                                                Svg.g [ SE.onClick (GoTo (lane.cellHref m)), SA.class "cell" ]
                                                    [ Svg.title [] [ Svg.text (lane.label ++ " · " ++ shortMonth m ++ ": " ++ plural c "doc") ]
                                                    , Svg.rect [ SA.x (f (labelW + toFloat i * cw)), SA.y (f y), SA.width (f cw), SA.height (f rowH), SA.fill "transparent" ] []
                                                    , Svg.rect
                                                        [ SA.x (f (cx - Basics.min sz (cw + 1) / 2))
                                                        , SA.y (f (y + rowH / 2 - sz / 2))
                                                        , SA.width (f (Basics.min sz (cw + 1)))
                                                        , SA.height (f sz)
                                                        , SA.fill lane.color
                                                        , SA.fillOpacity (f (0.45 + 0.55 * t))
                                                        ]
                                                        []
                                                    ]
                                            )
                                )
                       )
                )

        years =
            ms
                |> List.indexedMap
                    (\i m ->
                        if String.endsWith "-01" m then
                            [ Svg.line [ SA.x1 (f (labelW + toFloat i * cw)), SA.x2 (f (labelW + toFloat i * cw)), SA.y1 "0", SA.y2 (f (h - 14)), SA.class "gridln strong" ] []
                            , Svg.text_ [ SA.x (f (labelW + toFloat i * cw + 2)), SA.y (f (h - 3)), SA.class "axl" ] [ Svg.text (String.left 4 m) ]
                            ]

                        else
                            []
                    )
                |> List.concat
    in
    if List.isEmpty lanes then
        empty "Nothing to plot."

    else
        div [ class "lanes-w" ]
            [ div [ class "lanes xs" ]
                [ Svg.svg [ SA.viewBox ("0 0 " ++ f w ++ " " ++ f h), SA.class "chart", SA.style "--k:1.1" ]
                    (List.indexedMap row (List.map2 Tuple.pair lanes allCounts) ++ years)
                ]
            , if model.mobile then
                xsHint

              else
                text ""
            ]


orgLane : Entities -> Filters -> String -> List Doc -> Lane
orgLane ents base oid docs =
    { id = oid
    , label = orgName ents oid
    , color = catColor (orgCat ents oid)
    , href = orgHref ents oid
    , docs = docs
    , cellHref = monthDocsHref { base | org = oid }
    }



-- ANALYSIS HELPERS


metricOf : Model -> String -> Maybe Analysis.Metric
metricOf model pid =
    Dict.get pid model.an.metrics


{-| 1-based rank of a person on a metric (1 = highest).
-}
rankOn : Model -> String -> String -> Maybe Int
rankOn model key pid =
    case Dict.get key model.an.ranks |> Maybe.andThen (Dict.get pid) of
        Just r ->
            Just r

        Nothing ->
            rankAmong model.an.metrics key pid


rankKeys : List String
rankKeys =
    [ "degree", "weighted", "pagerank", "betweenness", "brokerage" ]


rankAmong : Dict String Analysis.Metric -> String -> String -> Maybe Int
rankAmong metrics key pid =
    let
        fn =
            metricValue key
    in
    Dict.get pid metrics
        |> Maybe.map (\m -> 1 + (metrics |> Dict.values |> List.filter (\x -> fn x > fn m) |> List.length))


metricValue : String -> Analysis.Metric -> Float
metricValue key m =
    case key of
        "degree" ->
            m.degree

        "weighted" ->
            m.weighted

        "pagerank" ->
            m.pagerank

        "betweenness" ->
            Maybe.withDefault 0 m.betweenness

        _ ->
            m.brokerage


communityOf : Model -> String -> Maybe Analysis.Community
communityOf model cid =
    model.an.communities |> List.filter (\c -> c.id == cid) |> List.head


{-| Colour for the N largest communities; others grey.
-}
communityColor : Model -> String -> String
communityColor model cid =
    case model.an.communities |> List.indexedMap Tuple.pair |> List.filter (\( _, c ) -> c.id == cid) |> List.head of
        Just ( i, _ ) ->
            if i < 8 then
                nthColor i

            else
                otherColor

        Nothing ->
            otherColor


sourceTag : Model -> String -> Html msg
sourceTag model field =
    if Set.member field model.an.fromFile then
        span [ class "prov file", title "From data/analysis.json" ] [ text "analysis.json" ]

    else
        span [ class "prov calc", title "Computed in your browser from docs.json + entities.json (analysis.json not available)" ] [ text "computed" ]


matchesName : String -> String -> Bool
matchesName a b =
    String.toLower (String.trim a) == String.toLower (String.trim b)


findingsForPerson : Model -> Person -> List Enriched.Finding
findingsForPerson model p =
    findingsList model |> List.filter (\fd -> List.any (\n -> matchesName n p.name || n == p.id) fd.people)


findingsForOrg : Model -> Org -> List Enriched.Finding
findingsForOrg model o =
    findingsList model |> List.filter (\fd -> List.any (\n -> n == o.id || matchesName n o.name) fd.orgs)


findingRow : Model -> Enriched.Finding -> Html Msg
findingRow model fd =
    div [ class "frow" ]
        [ div [ class "frow-h" ]
            [ statusChip fd.status
            , if fd.topic /= "" then
                span [ class "tag" ] [ text fd.topic ]

              else
                text ""
            , span [ class "muted small" ] [ text (fd.who ++ (if fd.date /= "" then " · " ++ fd.date else "")) ]
            , if String.startsWith "http" fd.url then
                srcRef fd.url

              else
                text ""
            ]
        , a [ class "frow-c", href ("/findings/?id=" ++ fd.id) ] [ text (clip 220 fd.claim) ]
        , div [ class "frow-e" ]
            (fd.evidence
                |> List.foldl (\e acc -> if List.any (\x -> x.doc == e.doc) acc then acc else acc ++ [ e ]) []
                |> List.take 4
                |> List.map
                    (\e ->
                        case Dict.get e.doc model.docIndex of
                            Just d ->
                                a [ href (docHref d.id), class "evd", title d.title ] [ text d.id ]

                            Nothing ->
                                if String.startsWith "http" e.doc then
                                    a [ href e.doc, target "_blank", rel "noopener noreferrer", class "evd" ] [ text "doc ↗" ]

                                else
                                    span [ class "evd" ] [ text e.doc ]
                    )
            )
        ]


{-| Lay out however many optional panels exist so each row fills 12 columns.
-}
autoRow : List (String -> Html msg) -> List (Html msg)
autoRow ps =
    let
        spans =
            case List.length ps of
                0 ->
                    []

                1 ->
                    [ "s12" ]

                2 ->
                    [ "s6", "s6" ]

                3 ->
                    [ "s4", "s4", "s4" ]

                4 ->
                    [ "s6", "s6", "s6", "s6" ]

                5 ->
                    [ "s4", "s4", "s4", "s6", "s6" ]

                n ->
                    List.repeat n "s4"
    in
    List.map2 (\p sp -> p sp) ps spans


{-| A search query for a term: quoted when it has spaces, so it matches as
a phrase.
-}
phraseQ : String -> String
phraseQ t =
    if String.contains " " (String.trim t) then
        "\"" ++ String.trim t ++ "\""

    else
        t



-- CONTRIBUTING (posts on X tagged #usaidfilesnet; see /contribute/)


{-| A new X post with a usaidfiles.net page's link and the contribution
hashtag filled in. `path` is the page's path (and ?query).
-}
xPostUrl : String -> String -> String
xPostUrl name path =
    "https://x.com/intent/tweet?text="
        ++ Url.percentEncode (name ++ ": ")
        ++ "&url="
        ++ Url.percentEncode ("https://usaidfiles.net" ++ path)
        ++ "&hashtags=usaidfilesnet"


{-| One line under a page title inviting a contribution about that page. -}
contribLine : String -> String -> String -> Html msg
contribLine lead name path =
    p [ class "contrib-line" ]
        [ text (lead ++ " ")
        , a [ href (xPostUrl name path), target "_blank", rel "noopener" ] [ text "Post it on X with #usaidfilesnet" ]
        , text " · "
        , a [ href "/contribute/" ] [ text "how it works" ]
        ]
