module PFind exposing (filteredFindings, leadHref, leadItem, sortedLeads, termSpark, viewFindings, viewLeads)

import Analysis
import Chart
import Data exposing (Entities)
import Dict exposing (Dict)
import Enriched exposing (Finding)
import Html exposing (..)
import Html.Attributes exposing (..)
import Html.Events exposing (..)
import Set
import Types exposing (..)
import Ui exposing (..)


qget : String -> Q -> String
qget k q =
    Dict.get k q |> Maybe.withDefault ""



-- FINDINGS


filteredFindings : Model -> Q -> List Finding
filteredFindings model q =
    let
        st =
            qget "status" q

        topic =
            qget "topic" q

        kind =
            qget "kind" q

        text_ =
            String.toLower (qget "q" q)

        org =
            qget "org" q

        focus =
            qget "id" q

        all =
            findingsList model
                |> List.filter
                    (\fd ->
                        (st == "" || Enriched.statusKey fd.status == st)
                            && (topic == "" || fd.topic == topic)
                            && (kind == "" || fd.kind == kind)
                            && (org == "" || List.member org fd.orgs)
                            && (text_ == "" || List.any (String.toLower >> String.contains text_) ([ fd.claim, fd.who, fd.analysis, fd.topic ] ++ fd.people ++ fd.orgs))
                    )
    in
    if focus == "" then
        all

    else
        List.filter (\fd -> fd.id == focus) all ++ List.filter (\fd -> fd.id /= focus) all


viewFindings : Model -> Entities -> Q -> Html Msg
viewFindings model ents q =
    let
        all =
            findingsList model

        shown =
            filteredFindings model q

        qWith k v =
            withQ "/findings/" (Dict.insert k v (Dict.remove "id" q))

        countBy fn list =
            list |> List.foldl (\x -> Dict.update (fn x) (\m -> Just (1 + Maybe.withDefault 0 m))) Dict.empty

        externalClaims =
            List.filter (\fd -> fd.kind /= "new_lead") all

        ownLeads =
            List.filter (\fd -> fd.kind == "new_lead") all

        -- status counts describe one population at a time: the external
        -- claims, unless the own-leads kind is selected
        scopeLeads =
            qget "kind" q == "new_lead"

        scope =
            if scopeLeads then
                ownLeads

            else
                externalClaims

        byStatus =
            countBy (.status >> Enriched.statusKey) scope

        topics =
            countBy .topic all |> Dict.toList |> List.filter (\( t, _ ) -> t /= "") |> List.sortBy (Tuple.second >> negate)

        kinds =
            countBy .kind all |> Dict.toList |> List.filter (\( t, _ ) -> t /= "")

        total =
            toFloat (Basics.max 1 (List.length scope))

        statusBar =
            div [ class "stackbar" ]
                (statusKeys
                    |> List.filterMap
                        (\s ->
                            Dict.get s byStatus
                                |> Maybe.map
                                    (\c ->
                                        let
                                            ( lbl, cls ) =
                                                statusLabel s
                                        in
                                        a [ href (qWith "status" s), class ("sb-seg " ++ cls), style "width" (String.fromFloat (100 * toFloat c / total) ++ "%"), title (lbl ++ ": " ++ String.fromInt c) ]
                                            [ text (String.fromInt c) ]
                                    )
                        )
                )

        evidenceRow e =
            case Dict.get e.doc model.docIndex of
                Just d ->
                    div [ class "ev" ]
                        [ div [ class "ev-h" ] [ a [ href (docHref d.id) ] [ text d.title ], span [ class "date" ] [ text (" " ++ orDash d.date ++ " · " ++ d.id) ] ]
                        , if e.quote /= "" then
                            blockquote [] [ text e.quote ]

                          else
                            text ""
                        ]

                Nothing ->
                    div [ class "ev" ]
                        [ div [ class "ev-h" ]
                            [ if String.startsWith "http" e.doc then
                                a [ href e.doc, target "_blank", rel "noopener noreferrer" ] [ text (clip 80 e.doc ++ " ↗") ]

                              else
                                span [ class "date" ] [ text e.doc ]
                            ]
                        , if e.quote /= "" then
                            blockquote [] [ text e.quote ]

                          else
                            text ""
                        ]

        card i fd =
            article [ classList [ ( "fcard", True ), ( "cur", i == model.cursor ), ( "focus", qget "id" q == fd.id ) ], id ("row-" ++ String.fromInt i) ]
                [ div [ class "fcard-h" ]
                    [ span [ class "fid" ] [ text fd.id ]
                    , statusChip fd.status
                    , if fd.kind /= "" then
                        a
                            [ href (qWith "kind" fd.kind)
                            , class
                                (if fd.kind == "new_lead" then
                                    "tag hot"

                                 else
                                    "tag"
                                )
                            ]
                            [ text
                                (if fd.kind == "community" then
                                    "#usaidfilesnet"

                                 else
                                    String.replace "_" " " fd.kind
                                )
                            ]

                      else
                        text ""
                    , if fd.topic /= "" then
                        a [ href (qWith "topic" fd.topic), class "tag" ] [ text fd.topic ]

                      else
                        text ""
                    , span [ class "fwho" ]
                        [ text
                            (fd.who
                                ++ (if fd.date /= "" then
                                        " · " ++ fd.date

                                    else
                                        ""
                                   )
                            )
                        ]
                    , if String.startsWith "http" fd.url then
                        a [ href fd.url, target "_blank", rel "noopener noreferrer", class "src" ]
                            [ text
                                (if fd.kind == "community" then
                                    "contributor's post ↗"

                                 else
                                    "claim source ↗"
                                )
                            ]

                      else
                        span [ class "src none" ] [ text "no claim URL" ]
                    ]
                , if model.mobile then
                    -- phones: claim + status up front, the rest one tap away
                    div [ class "fbody-m" ]
                        [ p [ class "claim" ] [ text fd.claim ]
                        , details
                            (class "fold fmore"
                                :: (if qget "id" q == fd.id then
                                        [ attribute "open" "" ]

                                    else
                                        []
                                   )
                            )
                            [ summary [] [ span [ class "fold-t" ] [ text ("Analysis & evidence · " ++ plural (List.length fd.evidence) "doc") ] ]
                            , div [ class "fold-b" ]
                                [ div [ class "k" ] [ text "OUR ANALYSIS" ]
                                , p [] [ text fd.analysis ]
                                , div [ class "chips" ]
                                    (List.map (personChipId model ents) fd.people
                                        ++ List.map (orgChipId ents) fd.orgs
                                    )
                                , div [ class "k" ] [ text ("EVIDENCE · " ++ String.fromInt (List.length fd.evidence) ++ " CITED") ]
                                , if List.isEmpty fd.evidence then
                                    empty "No documents cited."

                                  else
                                    div [] (List.map evidenceRow fd.evidence)
                                ]
                            ]
                        ]

                  else
                    div [ class "fcols" ]
                        [ div [ class "fclaim" ]
                            [ div [ class "k" ] [ text "CLAIM" ]
                            , p [ class "claim" ] [ text fd.claim ]
                            , div [ class "k" ] [ text "OUR ANALYSIS" ]
                            , p [] [ text fd.analysis ]
                            , div [ class "chips" ]
                                (List.map (personChipId model ents) fd.people
                                    ++ List.map (orgChipId ents) fd.orgs
                                )
                            ]
                        , div [ class "fev" ]
                            [ div [ class "k" ] [ text ("EVIDENCE · " ++ String.fromInt (List.length fd.evidence) ++ " CITED") ]
                            , if List.isEmpty fd.evidence then
                                empty "No documents cited."

                              else
                                div [] (List.map evidenceRow fd.evidence)
                            ]
                        ]
                ]
    in
    div [ class "page" ]
        [ div [ class "pagehead" ]
            [ h1 [] [ text "Findings: claims vs. evidence" ]
            , span [ class "pagesub" ] [ text "Claims made on X and in the news about these files, checked against the documents. Each cites the records it rests on, with quotes." ]
            ]
        , Ui.contribLine "Found something in the documents, or seen a claim we should check? Checked research is credited here." "Findings" "/findings/"
        , case model.findings of
            Have _ ->
                div []
                    [ div [ class "kpis m-hide" ]
                        (kpiT "external claims checked" (String.fromInt (List.length externalClaims)) "Claims made by others (on X, in the news) checked against the documents" "/findings/?kind=external"
                            :: kpiT "own leads" (String.fromInt (List.length ownLeads)) "Leads this archive's own analysis turned up (who: this archive); not claims by anyone else" "/findings/?kind=new_lead"
                            :: List.map
                                (\s ->
                                    kpi
                                        (Tuple.first (statusLabel s)
                                            ++ (if scopeLeads then
                                                    " · leads"

                                                else
                                                    " · claims"
                                               )
                                        )
                                        (String.fromInt (Dict.get s byStatus |> Maybe.withDefault 0))
                                        (qWith "status" s)
                                )
                                statusKeys
                        )
                    , statusBar
                    , if model.mobile then
                        let
                            pick k opts =
                                select [ onInput (\v -> ReplaceUrl (qWith k v)), class ("sel-" ++ k) ]
                                    (List.map (\( v, lbl ) -> option [ value v, selected (qget k q == v) ] [ text lbl ]) opts)
                        in
                        div [ class "controls fctl-m" ]
                            [ input [ type_ "search", placeholder "Filter claims, people, orgs…", value (qget "q" q), onInput (\v -> ReplaceUrl (qWith "q" v)), class "grow" ] []
                            , pick "status" (( "", "Any status" ) :: List.map (\st -> ( st, Tuple.first (statusLabel st) ++ " · " ++ String.fromInt (Dict.get st byStatus |> Maybe.withDefault 0) )) statusKeys)
                            , pick "kind" (( "", "All kinds" ) :: List.map (\( k, c ) -> ( k, String.replace "_" " " k ++ " · " ++ String.fromInt c )) kinds)
                            , pick "topic" (( "", "Any topic" ) :: List.map (\( t, c ) -> ( t, t ++ " · " ++ String.fromInt c )) topics)
                            , if Dict.isEmpty q then
                                text ""

                              else
                                a [ href "/findings/", class "clear btn" ] [ text "× clear" ]
                            ]

                      else
                        div [ class "controls" ]
                            [ input [ type_ "search", placeholder "Filter claims, people, orgs…", value (qget "q" q), onInput (\v -> ReplaceUrl (qWith "q" v)), class "grow" ] []
                            , div [ class "seg-group" ]
                                (segLink (qWith "status" "") (qget "status" q == "") "Any status"
                                    :: List.map (\s -> segLink (qWith "status" s) (qget "status" q == s) (Tuple.first (statusLabel s))) statusKeys
                                )
                            , div [ class "seg-group" ]
                                (segLink (qWith "kind" "") (qget "kind" q == "") "All kinds"
                                    :: List.map (\( k, c ) -> segLink (qWith "kind" k) (qget "kind" q == k) (String.replace "_" " " k ++ " " ++ String.fromInt c)) kinds
                                )
                            , if Dict.isEmpty q then
                                text ""

                              else
                                a [ href "/findings/", class "clear" ] [ text "× clear" ]
                            ]
                    , div [ class "grid" ]
                        [ div [ class "s9" ]
                            [ p [ class "count" ]
                                [ text
                                    (String.fromInt (List.length shown)
                                        ++ (if model.mobile then
                                                " shown · tap “Analysis & evidence” to expand"

                                            else
                                                " shown · j/k move · ⏎ opens the first cited document"
                                           )
                                    )
                                ]
                            , if List.isEmpty shown then
                                empty "No findings match."

                              else
                                div [] (List.indexedMap card shown)
                            ]
                        , if model.mobile then
                            -- topics are in the filter row above; the status
                            -- key repeats what the chips say
                            text ""

                          else
                            div [ class "s3 stack" ]
                                [ panel ""
                                    "TOP"
                                    "Topics"
                                    []
                                    [ div [ class "bars" ]
                                        (List.map
                                            (\( t, c ) ->
                                                a [ classList [ ( "bar-row", True ), ( "on", qget "topic" q == t ) ], href (qWith "topic" t) ]
                                                    [ span [ class "bl" ] [ text t ]
                                                    , Chart.meter (toFloat c) total
                                                    , span [ class "bn" ] [ text (String.fromInt c) ]
                                                    ]
                                            )
                                            topics
                                        )
                                    ]
                                , panel ""
                                    "KEY"
                                    "Status key"
                                    []
                                    [ ul [ class "plain dense" ]
                                        [ li [] [ statusChip "replicated", text " the documents show it" ]
                                        , li [] [ statusChip "partially supported", text " part holds, part doesn't" ]
                                        , li [] [ statusChip "extended", text " true, and the documents show more" ]
                                        , li [] [ statusChip "unverifiable", text " can't be checked against these files" ]
                                        , li [] [ statusChip "not supported", text " the documents don't back it" ]
                                        ]
                                    ]
                                ]
                        ]
                    ]

            other ->
                awaiting "data/enriched/findings.json" other
        ]



-- LEADS / ANALYSIS


leadHref : Analysis.Lead -> String
leadHref l =
    "/leads/?id=" ++ l.id


sortedLeads : Model -> Q -> List Analysis.Lead
sortedLeads model q =
    let
        focus =
            qget "id" q

        all =
            model.an.leads |> List.sortBy (.score >> negate)
    in
    List.filter (\l -> l.id == focus) all ++ List.filter (\l -> l.id /= focus) all


leadItem : Model -> Entities -> Bool -> Int -> Analysis.Lead -> Html Msg
leadItem model ents full i l =
    let
        top =
            model.an.leads |> List.map .score |> List.maximum |> Maybe.withDefault 1
    in
    div [ classList [ ( "lead", True ), ( "cur", i == model.cursor ) ], id ("row-" ++ String.fromInt i) ]
        [ div [ class "lead-h" ]
            [ span [ class "lead-score", title ("lead score " ++ fixed 2 l.score ++ " (top lead: " ++ fixed 2 top ++ ")") ] [ text (leadScoreText l.score) ]
            , span [ class "tag" ] [ text l.kind ]
            , a [ href (leadHref l), class "lead-t" ] [ text l.title ]
            ]
        , if full && model.mobile then
            -- phones: one line of detail, the rest one tap away
            details [ class "fold fmore" ]
                [ summary [] [ span [ class "fold-t" ] [ text (clip 90 l.detail) ] ]
                , div [ class "fold-b" ]
                    [ p [ class "lead-d" ] [ text l.detail ]
                    , div [ class "chips" ]
                        (List.map (personChipId model ents) l.people
                            ++ List.map (orgChipId ents) l.orgs
                            ++ List.map
                                (\d ->
                                    a [ href (docHref d), class "evd", title (Dict.get d model.docIndex |> Maybe.map .title |> Maybe.withDefault d) ] [ text d ]
                                )
                                (List.take 8 l.evidence)
                            ++ (if List.length l.evidence > 8 then
                                    [ span [ class "muted small" ] [ text ("+" ++ String.fromInt (List.length l.evidence - 8) ++ " docs") ] ]

                                else
                                    []
                               )
                        )
                    ]
                ]

          else if full then
            div []
                [ p [ class "lead-d" ] [ text l.detail ]
                , div [ class "chips" ]
                    (List.map (personChipId model ents) l.people
                        ++ List.map (orgChipId ents) l.orgs
                        ++ List.map
                            (\d ->
                                a [ href (docHref d), class "evd", title (Dict.get d model.docIndex |> Maybe.map .title |> Maybe.withDefault d) ] [ text d ]
                            )
                            (List.take 8 l.evidence)
                        ++ (if List.length l.evidence > 8 then
                                [ span [ class "muted small" ] [ text ("+" ++ String.fromInt (List.length l.evidence - 8) ++ " docs") ] ]

                            else
                                []
                           )
                    )
                ]

          else
            div [ class "lead-d small" ] [ text (clip 150 l.detail) ]
        ]


leadScoreText : Float -> String
leadScoreText v =
    if v >= 100 then
        String.fromInt (round v)

    else if v >= 10 then
        fixed 1 v

    else
        fixed 2 v


{-| Monthly values for a term from 2021-01 to 2024-12.
-}
termSpark : Model -> String -> List Float
termSpark model term =
    let
        series =
            Dict.get term model.an.termSeries |> Maybe.withDefault Dict.empty
    in
    Analysis.monthsSpan "2021-01" "2024-12" |> List.map (\m -> Dict.get m series |> Maybe.withDefault 0)


viewLeads : Model -> Entities -> Q -> Html Msg
viewLeads model ents q =
    let
        an =
            model.an

        leads =
            sortedLeads model q

        spikes =
            an.spikes |> List.sortBy (.z >> negate) |> List.take 40

        maxZ =
            spikes |> List.map .z |> List.maximum |> Maybe.withDefault 1

        entityCell s =
            if s.kind == "person" then
                personChipId model ents s.entity

            else
                orgChipId ents s.entity

        spikeHref s =
            if s.kind == "person" then
                case resolvePerson model ents s.entity of
                    Just p ->
                        monthDocsHref { emptyFilters | person = p.id } s.month

                    Nothing ->
                        monthDocsHref emptyFilters s.month

            else if s.kind == "org" then
                monthDocsHref { emptyFilters | org = s.entity } s.month

            else
                monthDocsHref { emptyFilters | q = s.entity } s.month

        watch =
            if List.isEmpty an.watchlist then
                Dict.keys an.termSeries

            else
                an.watchlist

        quarters =
            an.termsByQuarter |> Dict.keys |> List.sort
    in
    div [ class "page" ]
        [ div [ class "pagehead" ]
            [ h1 [] [ text "Leads & analysis" ]
            , span [ class "pagesub" ]
                [ text
                    (if Set.isEmpty an.fromFile then
                        "data/analysis.json not available yet: everything here is computed in your browser from the documents and headers."

                     else
                        "From data/analysis.json (generated " ++ an.generated ++ "); panels marked “computed” are filled in by the browser."
                    )
                ]
            ]
        , div [ class "grid" ]
            [ panel
                (if model.mobile then
                    "s7"

                 else
                    "s7 scroll tall"
                )
                "LEAD"
                ("Leads · " ++ String.fromInt (List.length leads))
                [ sourceTag model "leads" ]
                (if List.isEmpty leads then
                    [ empty "No leads." ]

                 else if model.mobile && not (Set.member "leads-all" model.showAll) && List.length leads > 15 then
                    -- phones: no scroll-in-scroll; the first 15, then a button
                    List.indexedMap (leadItem model ents True) (List.take 15 leads)
                        ++ [ button [ class "more", onClick (ShowAll "leads-all") ] [ text ("Show all " ++ String.fromInt (List.length leads)) ] ]

                 else
                    List.indexedMap (leadItem model ents True) leads
                )
            , div [ class "s5 stack" ]
                [ panelM model.mobile
                    "flush scroll tall"
                    "SPK"
                    "Activity spikes (z-score vs. 2021–24 baseline)"
                    ( "Spikes", String.fromInt (List.length spikes) ++ " months that stand out" )
                    [ sourceTag model "spikes" ]
                    [ tbl [ tht "Month", tht "Entity", thn "Docs", thn "z", th [] [] ]
                        (List.map
                            (\s ->
                                tr []
                                    [ td [ class "date" ] [ a [ href (spikeHref s) ] [ text s.month ] ]
                                    , td [] [ entityCell s ]
                                    , tdn [ numLink (spikeHref s) (String.fromInt s.count) ]
                                    , tdn [ text (fixed 1 s.z) ]
                                    , td [ class "mcell" ] [ Chart.meter s.z maxZ ]
                                    ]
                            )
                            spikes
                        )
                    ]
                ]
            , panelM model.mobile
                "s6 flush"
                "BRKR"
                "Brokers: who connects otherwise separate groups"
                ( "Brokers", "who connects separate groups" )
                [ sourceTag model "brokers" ]
                [ tbl [ tht "Person", thn "Betweenness", thn "Orgs", tht "Bridges" ]
                    (List.map
                        (\b ->
                            tr []
                                [ td [] [ personChipId model ents b.person ]
                                , tdn
                                    [ text
                                        (if b.betweenness > 0 && b.betweenness /= toFloat b.nBridged then
                                            fixed 3 b.betweenness

                                         else
                                            "—"
                                        )
                                    ]
                                , tdn [ text (String.fromInt b.nBridged) ]
                                , td [ class "small" ] [ text (b.orgsBridged |> List.take 6 |> List.map (orgName ents) |> String.join ", ") ]
                                ]
                        )
                        (List.take 25 an.brokers)
                    )
                ]
            , panelM model.mobile
                "s6 flush"
                "EXT"
                "External bridges: outsiders with USAID contacts"
                ( "Bridges", "outsiders with USAID contacts" )
                [ sourceTag model "external_bridges" ]
                [ tbl [ tht "Person", tht "Org", thn "USAID contacts", thn "Docs" ]
                    (List.map
                        (\b ->
                            tr []
                                [ td [] [ personChipId model ents b.person ]
                                , td [] [ orgChipId ents b.org ]
                                , tdn [ text (String.fromInt b.usaidContacts) ]
                                , tdn
                                    [ case resolvePerson model ents b.person of
                                        Just p ->
                                            numLink (docsHref { emptyFilters | person = p.id, org = "usaid" }) (String.fromInt b.nDocs)

                                        Nothing ->
                                            text (String.fromInt b.nDocs)
                                    ]
                                ]
                        )
                        (List.take 25 an.bridges)
                    )
                ]
            , panelM model.mobile
                "s6 flush"
                "TERM"
                "Watchlist terms · docs per month, 2021–24"
                ( "Watchlist", "terms · docs per month" )
                [ sourceTag model "term_series" ]
                (if Dict.isEmpty an.termSeries then
                    [ empty
                        (if model.texts == Loading then
                            "Waiting for full text to load…"

                         else
                            "No term series."
                        )
                    ]

                 else
                    [ tbl [ tht "Term", tht "Trend", thn "Docs", tht "Peak" ]
                        (watch
                            |> List.map
                                (\t ->
                                    let
                                        series =
                                            Dict.get t an.termSeries |> Maybe.withDefault Dict.empty

                                        peak =
                                            series |> Dict.toList |> List.sortBy (Tuple.second >> negate) |> List.head
                                    in
                                    tr []
                                        [ td [] [ a [ href (docsHref { emptyFilters | q = Ui.phraseQ t, sort = "date-asc" }) ] [ text t ] ]
                                        , td [] [ Chart.spark 180 18 (termSpark model t) ]
                                        , tdn [ numLink (docsHref { emptyFilters | q = Ui.phraseQ t, sort = "date-asc" }) (num (List.sum (Dict.values series))) ]
                                        , td [ class "date" ]
                                            [ case peak of
                                                Just ( m, v ) ->
                                                    a [ href (monthDocsHref { emptyFilters | q = t } m) ] [ text (m ++ " (" ++ num v ++ ")") ]

                                                Nothing ->
                                                    text ""
                                            ]
                                        ]
                                )
                        )
                    ]
                )
            , panelM model.mobile
                "s6 flush"
                "TOPT"
                "Top terms"
                ( "Top terms", "overall and by quarter" )
                [ sourceTag model "terms" ]
                (if List.isEmpty an.termsOverall && Dict.isEmpty an.termsByQuarter then
                    [ awaiting "data/analysis.json" model.analysisFile ]

                 else
                    [ div [ class "chips pad" ]
                        (List.map (\t -> a [ href (docsHref { emptyFilters | q = t.term, sort = "date-asc" }), class "chip" ] [ text (t.term ++ " · " ++ num t.score) ]) (List.take 40 an.termsOverall))
                    , if List.isEmpty quarters then
                        text ""

                      else
                        div [ class "tw" ]
                            [ table [ class "t qterms" ]
                                [ thead [] [ tr [] (List.map tht quarters) ]
                                , tbody []
                                    (List.range 0 7
                                        |> List.map
                                            (\r ->
                                                tr []
                                                    (List.map
                                                        (\qq ->
                                                            td [ class "small" ]
                                                                [ case Dict.get qq an.termsByQuarter |> Maybe.andThen (List.drop r >> List.head) of
                                                                    Just t ->
                                                                        a [ href (docsHref { emptyFilters | q = t.term, sort = "date-asc" }) ] [ text t.term ]

                                                                    Nothing ->
                                                                        text ""
                                                                ]
                                                        )
                                                        quarters
                                                    )
                                            )
                                    )
                                ]
                            ]
                    ]
                )
            , panelM model.mobile
                "s6 flush"
                "LIFT"
                "Org co-occurrence lift (≥3 docs)"
                ( "Lift", "org pairs named together (≥3 docs)" )
                [ sourceTag model "org_cooccurrence" ]
                [ tbl [ tht "Org A", tht "Org B", thn "Docs", thn "Lift" ]
                    (an.cooc
                        |> List.filter (\c -> c.docs >= 3)
                        |> List.sortBy (.lift >> negate)
                        |> List.take 25
                        |> List.map
                            (\c ->
                                tr []
                                    [ td [] [ orgChipId ents c.a ]
                                    , td [] [ orgChipId ents c.b ]
                                    , tdn [ numLink (docsHref { emptyFilters | org = c.a, org2 = c.b, sort = "date-asc" }) (String.fromInt c.docs) ]
                                    , tdn [ text (fixed 1 c.lift ++ "×") ]
                                    ]
                            )
                    )
                ]
            , panelM model.mobile
                "s6 flush"
                "COMM"
                "Communities"
                ( "Communities", String.fromInt (List.length an.communities) ++ " clusters" )
                [ sourceTag model "communities" ]
                [ tbl [ tht "Community", thn "Size", tht "Top orgs", tht "Top terms" ]
                    (List.map
                        (\c ->
                            tr []
                                [ td [] [ a [ href ("/graph/?comm=" ++ c.id), class "chip" ] [ swatch (communityColor model c.id), text c.label ] ]
                                , tdn [ text (String.fromInt c.size) ]
                                , td [ class "small" ] [ text (c.topOrgs |> List.take 4 |> List.map (orgName ents) |> String.join ", ") ]
                                , td [ class "small" ] [ text (String.join ", " (List.take 5 c.topTerms)) ]
                                ]
                        )
                        (List.take 20 an.communities)
                    )
                ]
            ]
        ]
