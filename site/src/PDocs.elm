module PDocs exposing (citingFindings, filteredDocs, neighbors, relatedDocs, viewDoc, viewDocs)

import Chart
import Data exposing (Doc, Entities)
import Dict exposing (Dict)
import Enriched
import Html exposing (..)
import Html.Attributes exposing (..)
import Html.Events exposing (..)
import Json.Decode
import Search
import Set
import Types exposing (..)
import Ui exposing (..)


filteredDocs : Model -> List Doc -> Filters -> List Doc
filteredDocs model docs f =
    let
        q =
            String.toLower (String.trim model.docQuery)

        query =
            Search.parse model.docQuery

        matches d =
            q
                == ""
                || String.toLower d.id
                == q
                || (String.length q >= 2 && Search.matches query (String.toLower d.title) (Dict.get d.id model.lowerTexts |> Maybe.withDefault ""))

        -- hdr=1: the person, or someone from the org, is on the message header
        hdrOk d =
            if f.hdr == "" || f.hdr == "0" then
                True

            else
                let
                    hdrPeople =
                        d.from ++ d.to

                    orgMembers oid =
                        case model.entities of
                            Loaded ents ->
                                Dict.get oid ents.orgs |> Maybe.map .people |> Maybe.withDefault []

                            _ ->
                                []
                in
                (f.person == "" || List.member f.person hdrPeople)
                    && (f.org == "" || List.any (\pid -> List.member pid hdrPeople) (orgMembers f.org))
                    && (f.person /= "" || f.org /= "" || not (List.isEmpty d.from))

        month d =
            String.left 7 d.date

        inRange d =
            (f.from == "" || (d.date /= "" && month d >= f.from))
                && (f.to == "" || (d.date /= "" && month d <= f.to))
    in
    docs
        |> List.filter
            (\d ->
                (f.docType == "" || d.type_ == f.docType)
                    && (f.batch == "" || String.fromInt d.batch == f.batch)
                    && (f.person == "" || List.member f.person d.people)
                    && (f.org == "" || List.member f.org d.orgs)
                    && (f.org2 == "" || List.member f.org2 d.orgs)
                    && inRange d
                    && hdrOk d
                    && matches d
            )
        |> sortDocs f.sort


viewDocs : Model -> Entities -> List Doc -> Filters -> Html Msg
viewDocs model ents docs f =
    let
        q =
            String.toLower (String.trim model.docQuery)

        query =
            Search.parse model.docQuery

        textReady =
            not (Dict.isEmpty model.lowerTexts)

        filtered =
            filteredDocs model docs f

        types =
            docs |> List.map .type_ |> Set.fromList |> Set.toList

        totalPages =
            List.sum (List.map .pages filtered)

        anyFilter =
            f /= emptyFilters || q /= ""

        activeChip label clear =
            span [ class "fchip" ] [ text label, button [ class "x", onClick (SetFilters clear), title "Remove filter" ] [ text "×" ] ]

        typeCounts =
            filtered
                |> List.foldl (\d -> Dict.update d.type_ (\m -> Just (1 + Maybe.withDefault 0 m))) Dict.empty
                |> Dict.toList
                |> List.sortBy (Tuple.second >> negate)

        orgCounts =
            filtered
                |> List.concatMap .orgs
                |> List.foldl (\o -> Dict.update o (\m -> Just (1 + Maybe.withDefault 0 m))) Dict.empty
                |> Dict.toList
                |> List.sortBy (Tuple.second >> negate)
                |> List.take 14

        maxOrg =
            orgCounts |> List.map Tuple.second |> List.maximum |> Maybe.withDefault 1 |> toFloat

        peopleCounts =
            filtered
                |> List.concatMap .people
                |> List.foldl (\o -> Dict.update o (\m -> Just (1 + Maybe.withDefault 0 m))) Dict.empty
                |> Dict.toList
                |> List.sortBy (Tuple.second >> negate)
                |> List.take 12

        maxP =
            peopleCounts |> List.map Tuple.second |> List.maximum |> Maybe.withDefault 1 |> toFloat
    in
    div [ class "page" ]
        [ div [ class "pagehead" ]
            [ h1 [] [ text "Documents" ]
            , span [ class "pagesub" ] [ text (String.fromInt (List.length filtered) ++ " of " ++ String.fromInt (List.length docs) ++ " · " ++ thousands totalPages ++ " pages") ]
            ]
        , div [ class "controls" ]
            [ input
                [ type_ "search"
                , placeholder
                    (if model.mobile then
                        "Search titles and full text…"

                     else if textReady then
                        "Search titles and full text: whole words · \"exact phrase\" · a OR b · -exclude"

                     else
                        "Search titles (full text still loading)…"
                    )
                , value model.docQuery
                , onInput SetDocQuery
                , class "grow"
                , id "doc-search"
                ]
                []
            , select [ onInput (\v -> SetFilters { f | docType = v }) ] (option [ value "" ] [ text "All types" ] :: List.map (\t -> option [ value t, selected (t == f.docType) ] [ text t ]) types)
            , select [ onInput (\v -> SetFilters { f | batch = v }) ]
                [ option [ value "" ] [ text "Both batches" ]
                , option [ value "1", selected (f.batch == "1") ] [ text "Batch 1 (Nov 24–25)" ]
                , option [ value "2", selected (f.batch == "2") ] [ text "Batch 2 (Dec 3)" ]
                ]
            , select [ onInput (\v -> SetFilters { f | sort = v }) ]
                [ option [ value "", selected (f.sort == "") ] [ text "Newest first" ]
                , option [ value "date-asc", selected (f.sort == "date-asc") ] [ text "Oldest first" ]
                , option [ value "title", selected (f.sort == "title") ] [ text "Title A–Z" ]
                , option [ value "pages", selected (f.sort == "pages") ] [ text "Most pages" ]
                ]
            , label [ class "inline" ] [ text "From ", input [ type_ "month", value f.from, onInput (\v -> SetFilters { f | from = v }) ] [] ]
            , label [ class "inline" ] [ text "to ", input [ type_ "month", value f.to, onInput (\v -> SetFilters { f | to = v }) ] [] ]
            ]
        , if anyFilter then
            div [ class "controls" ]
                [ if f.person /= "" then
                    activeChip ("Person: " ++ personName ents f.person) { f | person = "" }

                  else
                    text ""
                , if f.org /= "" then
                    activeChip ("Org: " ++ orgName ents f.org) { f | org = "" }

                  else
                    text ""
                , if f.org2 /= "" then
                    activeChip ("And org: " ++ orgName ents f.org2) { f | org2 = "" }

                  else
                    text ""
                , if f.from /= "" || f.to /= "" then
                    activeChip
                        ("Dates: "
                            ++ (if f.from == "" then
                                    "…"

                                else
                                    f.from
                               )
                            ++ " → "
                            ++ (if f.to == "" then
                                    "…"

                                else
                                    f.to
                               )
                        )
                        { f | from = "", to = "" }

                  else
                    text ""
                , if f.docType /= "" then
                    activeChip ("Type: " ++ f.docType) { f | docType = "" }

                  else
                    text ""
                , if f.hdr /= "" && f.hdr /= "0" then
                    activeChip
                        (if f.org /= "" then
                            "Their staff on the header"

                         else if f.person /= "" then
                            "They are on the header"

                         else
                            "Has a message header"
                        )
                        { f | hdr = "" }

                  else
                    text ""
                , if (f.person /= "" || f.org /= "") && (f.hdr == "" || f.hdr == "0") then
                    button [ class "seg", onClick (SetFilters { f | hdr = "1" }), title "Only documents where they (or their staff) sent or received the message, not ones that merely mention them" ] [ text "On the header only" ]

                  else
                    text ""
                , a [ href "/docs/", class "clear" ] [ text "Clear all" ]
                ]

          else
            text ""
        , div [ class "grid" ]
            [ panel "s8" "HIST" "Results by month · by type" [] [ activity model ents "type" f filtered 120 ]
            , panel "s4"
                "TYPE"
                "Types in results"
                []
                [ div [ class "bars" ]
                    (List.map
                        (\( t, c ) ->
                            a [ class "bar-row", href (docsHref { f | docType = t }) ]
                                [ span [ class "bl" ] [ swatch (typeColor t), text t ]
                                , Chart.meter (toFloat c) (toFloat (List.length filtered))
                                , span [ class "bn" ] [ text (String.fromInt c) ]
                                ]
                        )
                        (List.take 8 typeCounts)
                    )
                ]
            , panel "s8 flush m-first"
                "LIST"
                "Documents"
                [ span [ class "hint on-fine" ] [ text "j/k move · ⏎ open" ] ]
                [ div [ class "tw" ]
                    [ table [ class "t docs" ]
                        [ thead [] [ tr [] [ tht "Date", tht "Type", tht "Title", tht "Orgs", thn "Pp", thn "Ppl" ] ]
                        , tbody []
                            (List.indexedMap
                                (\i d ->
                                    tr [ onClick (OpenDoc d.id), classList [ ( "clk", True ), ( "cur", i == model.cursor ) ], id ("row-" ++ String.fromInt i) ]
                                        [ td [ class "date" ] [ text (orDash d.date) ]
                                        , td [] [ span [ class "ty" ] [ swatch (typeColor d.type_), text d.type_ ] ]
                                        , td [ class "ttl" ]
                                            [ -- the row opens the document too; keep the click to one history entry
                                              a [ href (docHref d.id), class "title", stopPropagationOn "click" (Json.Decode.succeed ( SetHighlight (String.trim model.docQuery), True )) ]
                                                (if String.length q >= 2 then
                                                    Search.highlight query d.title

                                                 else
                                                    [ text d.title ]
                                                )
                                            , span [ class "docid" ] [ text d.id ]
                                            , if String.length q >= 2 && Search.firstHit query (String.toLower d.title) == Nothing then
                                                case Search.snippet query (Dict.get d.id model.lowerTexts |> Maybe.withDefault "") (textOf model d.id) of
                                                    Just s ->
                                                        div [ class "snippet" ] (Search.highlight query s)

                                                    Nothing ->
                                                        text ""

                                              else
                                                text ""
                                            ]
                                        , td [ class "orgsw" ] (List.map (\o -> span [ class "sw", style "background" (catColor (orgCat ents o)), title (orgName ents o) ] []) (List.take 10 d.orgs))
                                        , tdn [ text (String.fromInt d.pages) ]
                                        , tdn [ text (String.fromInt (List.length d.people)) ]
                                        ]
                                )
                                filtered
                            )
                        ]
                    ]
                ]
            , div [ class "s4 stack" ]
                [ panel ""
                    "ORGS"
                    "Orgs in results"
                    []
                    [ div [ class "bars" ]
                        (List.map
                            (\( o, c ) ->
                                a [ class "bar-row", href (docsHref { f | org = o }) ]
                                    [ span [ class "bl" ] [ swatch (catColor (orgCat ents o)), text (orgName ents o) ]
                                    , Chart.meter (toFloat c) maxOrg
                                    , span [ class "bn" ] [ text (String.fromInt c) ]
                                    ]
                            )
                            orgCounts
                        )
                    ]
                , panel ""
                    "PPL"
                    "People in results"
                    []
                    [ div [ class "bars" ]
                        (List.map
                            (\( pid, c ) ->
                                a [ class "bar-row", href (docsHref { f | person = pid }) ]
                                    [ span [ class "bl" ] [ text (personName ents pid) ]
                                    , Chart.meter (toFloat c) maxP
                                    , span [ class "bn" ] [ text (String.fromInt c) ]
                                    ]
                            )
                            peopleCounts
                        )
                    ]
                ]
            ]
        ]


{-| Previous / next document in date order.
-}
neighbors : Model -> String -> ( Maybe String, Maybe String )
neighbors model id =
    let
        go prev l =
            case l of
                x :: rest ->
                    if x == id then
                        ( prev, List.head rest )

                    else
                        go (Just x) rest

                [] ->
                    ( Nothing, Nothing )
    in
    go Nothing model.docOrder


viewDoc : Model -> Entities -> Doc -> Html Msg
viewDoc model ents d =
    let
        body =
            textOf model d.id

        hlQuery =
            if String.length (String.trim model.highlight) >= 2 then
                Search.parse model.highlight

            else
                []

        hits =
            Search.count hlQuery body

        machine =
            String.contains "ocr" d.method || d.method == "whisper"

        peopleIn ids =
            ids |> List.filterMap (\pid -> Dict.get pid ents.people) |> List.map (\x -> li [] [ personLine ents x ])

        mentioned =
            List.filter (\pid -> not (List.member pid d.from) && not (List.member pid d.to)) d.people

        group heading ids =
            if List.isEmpty ids then
                text ""

            else
                div [ class "group" ] [ h4 [] [ text (heading ++ " · " ++ String.fromInt (List.length ids)) ], ul [ class "plain" ] (peopleIn ids) ]

        ( prev, next ) =
            neighbors model d.id

        navDoc lbl key m =
            case m |> Maybe.andThen (\i -> Dict.get i model.docIndex) of
                Just x ->
                    a [ href (docHref x.id), class "docnav", title x.title ] [ span [ class "kbd" ] [ text key ], text (" " ++ lbl ++ " · " ++ orDash x.date ++ " · " ++ clip 40 x.title) ]

                Nothing ->
                    text ""

        citing =
            citingFindings (findingsList model) d

        related =
            relatedDocs model.docIndex d

        peopleBody =
            [ group "Sent" d.from
            , group "Received / cc" (List.filter (\x -> not (List.member x d.from)) d.to)
            , if List.isEmpty d.toAddrs then
                text ""

              else
                div [ class "small muted" ] [ text ("Also addressed to: " ++ String.join "; " d.toAddrs) ]
            , group "Named in the text" mentioned
            ]

        orgsBody =
            [ div [ class "chips" ] (List.filterMap (\oid -> Dict.get oid ents.orgs |> Maybe.map (orgChip ents)) d.orgs) ]

        citingBody =
            List.map
                (\fd ->
                    div [ class "fmini" ]
                        [ statusChip fd.status
                        , a [ href ("/findings/?id=" ++ fd.id) ] [ text (clip 140 fd.claim) ]
                        , if fd.kind == "community" && String.startsWith "http" fd.url then
                            div [ class "muted small" ]
                                [ text ("#usaidfilesnet research by " ++ fd.who ++ " · ")
                                , a [ href fd.url, target "_blank", rel "noopener noreferrer" ] [ text "post ↗" ]
                                ]

                          else
                            text ""
                        , div [] (List.filter (\e -> e.doc == d.id && e.quote /= "") fd.evidence |> List.map (\e -> blockquote [] [ text e.quote ]))
                        ]
                )
                citing

        relatedBody =
            if List.isEmpty related then
                [ empty "None with much overlap." ]

            else
                [ ul [ class "plain dense" ]
                    (List.map
                        (\( x, _ ) ->
                            li [] [ span [ class "date" ] [ text (orDash x.date) ], text " ", a [ href (docHref x.id) ] [ text (clip 70 x.title) ], span [ class "docid" ] [ text x.id ] ]
                        )
                        related
                    )
                ]

        textBlock =
            [ div [ class "controls" ]
                [ input
                    [ type_ "search"
                    , placeholder
                        (if model.mobile then
                            "Highlight words in this document…"

                         else
                            "Highlight in this document: whole words, \"phrase\", a OR b…"
                        )
                    , value model.highlight
                    , onInput SetHighlight
                    , class "grow"
                    ]
                    []
                , if hits > 0 then
                    span [ class "count" ] [ text (String.fromInt hits ++ " matches") ]

                  else
                    text ""
                ]
            , case model.texts of
                Loaded _ ->
                    if body == "" then
                        p [ class "warn" ] [ text "No text for this document (original could not be retrieved)." ]

                    else
                        pre [ class "doctext" ] (Search.highlight hlQuery body)

                Failed e ->
                    p [ class "warn" ] [ text e ]

                Loading ->
                    p [ class "loading" ] [ text "Loading full text (7 MB)…" ]
            ]

        names ids =
            let
                ns =
                    List.map (personName ents) ids
            in
            String.join ", " (List.take 2 ns)
                ++ (if List.length ns > 2 then
                        " +" ++ String.fromInt (List.length ns - 2)

                    else
                        ""
                   )

        orgNames =
            let
                ns =
                    List.filterMap (\oid -> Dict.get oid ents.orgs |> Maybe.map .name) d.orgs
            in
            String.join ", " (List.take 2 ns)
                ++ (if List.length ns > 2 then
                        " +" ++ String.fromInt (List.length ns - 2)

                    else
                        ""
                   )

        position =
            List.indexedMap Tuple.pair model.docOrder
                |> List.filter (\( _, x ) -> x == d.id)
                |> List.head
                |> Maybe.map (\( i, _ ) -> String.fromInt (i + 1) ++ " / " ++ String.fromInt (List.length model.docOrder))
                |> Maybe.withDefault ""

        barLink lbl m =
            case m of
                Just x ->
                    a [ href (docHref x), class "btn" ] [ text lbl ]

                Nothing ->
                    span [ class "btn off" ] [ text lbl ]

        header_ =
            [ crumbs [ ( "/docs/", "Documents" ) ] d.id
            , div [ class "pagehead" ]
                [ h1 [] [ text d.title ] ]
            , Ui.contribLine "Spot an error, or know more about this document?" d.title (docHref d.id)
            , div [ class "metaline" ]
                [ span [ class "ty" ] [ swatch (typeColor d.type_), text d.type_ ]
                , span [] [ text (prettyDate d.date) ]
                , if d.dateLast /= "" then
                    span [ class "warnfg", title "Email/chat thread: the first message is the document date; later replies run to this date" ] [ text ("thread runs to " ++ prettyDate d.dateLast) ]

                  else
                    text ""
                , span [] [ text ("Batch " ++ String.fromInt d.batch) ]
                , span [] [ text (String.fromInt d.pages ++ " pp") ]
                , span [] [ text (thousands d.words ++ " words") ]
                , span [] [ text ("text: " ++ d.method) ]
                , a [ href d.sourceUrl, target "_blank", rel "noopener", class "source" ] [ text "OFFICIAL FILE AT USAID.GOV ↗" ]
                ]
            , if machine then
                p [ class "warn" ] [ text ("Text via " ++ d.method ++ ": expect recognition errors, check the original before quoting.") ]

              else
                text ""
            ]
    in
    if model.mobile then
        -- phones: the text is what you came for, so the side panels fold
        -- into one-line sections above it and prev/next sit in a bottom bar
        div [ class "page docpage-m" ]
            (header_
                ++ [ div [ class "folds" ]
                        [ fold "PPL" ("People · " ++ String.fromInt (List.length d.people)) (names (d.from ++ List.filter (\x -> not (List.member x d.from)) d.to ++ mentioned)) False peopleBody
                        , fold "ORGS" ("Orgs · " ++ String.fromInt (List.length d.orgs)) orgNames False orgsBody
                        , if List.isEmpty citing then
                            text ""

                          else
                            fold "FIND" ("Findings · " ++ String.fromInt (List.length citing)) (citing |> List.head |> Maybe.map (.claim >> clip 60) |> Maybe.withDefault "") False citingBody
                        , fold "REL" ("Related · " ++ String.fromInt (List.length related)) "shared people & orgs" False relatedBody
                        ]
                   ]
                ++ textBlock
                ++ [ nav [ class "docbar", attribute "aria-label" "Previous and next document" ]
                        [ barLink "‹ Prev" prev
                        , span [ class "docbar-pos" ] [ text position ]
                        , barLink "Next ›" next
                        ]
                   ]
            )

    else
        div [ class "page" ]
            (header_
                ++ [ div [ class "docnavs" ] [ navDoc "prev" "[" prev, navDoc "next" "]" next ]
                   , div [ class "grid" ]
                        [ div [ class "s4 stack" ]
                            [ panel "" "PPL" ("People · " ++ String.fromInt (List.length d.people)) [] peopleBody
                            , panel "" "ORGS" ("Organizations · " ++ String.fromInt (List.length d.orgs)) [] orgsBody
                            , if List.isEmpty citing then
                                text ""

                              else
                                panel "" "FIND" ("Findings citing this · " ++ String.fromInt (List.length citing)) [] citingBody
                            , panel "" "REL" "Related documents" [ span [ class "hint" ] [ text "shared people & orgs" ] ] relatedBody
                            ]
                        , div [ class "s8" ] textBlock
                        ]
                   ]
            )


{-| Findings whose evidence cites this document.
-}
citingFindings : List Enriched.Finding -> Doc -> List Enriched.Finding
citingFindings findings d =
    findings |> List.filter (\fd -> List.any (\e -> e.doc == d.id || e.doc == d.sourceUrl) fd.evidence)


{-| Up to 8 documents sharing the most people (x2) and non-USAID orgs.
-}
relatedDocs : Dict String Doc -> Doc -> List ( Doc, Int )
relatedDocs docIndex d =
    docIndex
        |> Dict.values
        |> List.filter (\x -> x.id /= d.id)
        |> List.map
            (\x ->
                ( x
                , List.length (List.filter (\p -> List.member p d.people) x.people)
                    * 2
                    + List.length (List.filter (\o -> o /= "usaid" && List.member o d.orgs) x.orgs)
                )
            )
        |> List.filter (\( _, s ) -> s >= 3)
        |> List.sortBy (Tuple.second >> negate)
        |> List.take 8
