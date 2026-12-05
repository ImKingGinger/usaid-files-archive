module Terminal exposing (moneyPoints, view)

import Chart
import Data exposing (Doc, Entities)
import Dict exposing (Dict)
import Enriched
import Html exposing (..)
import Html.Attributes exposing (..)
import Html.Events exposing (..)
import Money
import PFind
import PViz
import Types exposing (..)
import Ui exposing (..)


{-| (org, USAID awards, federal total, doc count): the same federal figure
as every other page (Money.federal over orgs.json); analysis.json only while
orgs.json is missing.
-}
moneyPoints : Model -> Entities -> List { org : String, usaid : Float, federal : Float, docs : Int }
moneyPoints model ents =
    case model.eOrgs of
        Have eo ->
            eo
                |> Dict.toList
                |> List.filterMap
                    (\( oid, e ) ->
                        case ( Money.federal e, Dict.get oid ents.orgs ) of
                            ( Just sp, Just o ) ->
                                Just { org = oid, usaid = sp.usaid, federal = sp.total, docs = List.length o.docs }

                            _ ->
                                Nothing
                    )

        _ ->
            model.an.money |> List.map (\m -> { org = m.org, usaid = m.usaid, federal = m.federal, docs = m.docCount })


view : Model -> Entities -> List Doc -> Html Msg
view model ents docs =
    let
        an =
            model.an

        dated =
            List.filter (\d -> d.date /= "") docs

        undated =
            List.filter (\d -> d.date == "") docs

        recent =
            dated |> List.sortBy .date |> List.reverse |> List.take 14

        findings =
            findingsList model

        externalClaims =
            List.filter (\fd -> fd.kind /= "new_lead") findings

        ownLeads =
            List.filter (\fd -> fd.kind == "new_lead") findings

        byStatus =
            externalClaims |> List.foldl (\fd -> Dict.update (Enriched.statusKey fd.status) (\m -> Just (1 + Maybe.withDefault 0 m))) Dict.empty

        topOrgs =
            ents.orgs |> Dict.values |> List.sortBy (\o -> negate (List.length o.docs)) |> List.take 18

        maxOrg =
            topOrgs |> List.map (.docs >> List.length) |> List.maximum |> Maybe.withDefault 1 |> toFloat

        topPeople =
            ents.people |> Dict.values |> List.sortBy (docCount >> negate) |> List.take 18

        maxP =
            topPeople |> List.map docCount |> List.maximum |> Maybe.withDefault 1 |> toFloat

        qSpark ids =
            let
                byQ =
                    docsFor model ids
                        |> List.filter (\d -> String.length d.date >= 7)
                        |> List.foldl (\d -> Dict.update (String.left 4 d.date ++ "Q" ++ String.fromInt (((String.slice 5 7 d.date |> String.toInt |> Maybe.withDefault 1) - 1) // 3 + 1)) (\c -> Just (1 + Maybe.withDefault 0 c))) Dict.empty
            in
            List.range 2021 2024 |> List.concatMap (\y -> List.map (\qq -> Dict.get (String.fromInt y ++ "Q" ++ String.fromInt qq) byQ |> Maybe.withDefault 0 |> toFloat) [ 1, 2, 3, 4 ])

        span_ =
            dateSpan dated

        totalPages =
            List.sum (List.map .pages docs)

        totalWords =
            List.sum (List.map .words docs)

        leads =
            PFind.sortedLeads model Dict.empty |> List.take 9

        watch =
            (if List.isEmpty an.watchlist then
                Dict.keys an.termSeries

             else
                an.watchlist
            )
                |> List.take 12

        mpts =
            moneyPoints model ents |> List.filter (\m -> m.usaid > 0 || m.federal > 0)

        moneyTop =
            mpts |> List.sortBy (\m -> negate (Basics.max m.usaid m.federal)) |> List.take 7

        -- least-squares trend of docs on log10(federal); label only the orgs
        -- furthest from it, the rest get hover titles
        trendOutliers =
            let
                pts =
                    mpts |> List.filter (\m -> m.federal > 0) |> List.map (\m -> ( logBase 10 m.federal, toFloat m.docs, m.org ))

                nP =
                    toFloat (Basics.max 1 (List.length pts))

                mx =
                    (pts |> List.map (\( x, _, _ ) -> x) |> List.sum) / nP

                my =
                    (pts |> List.map (\( _, y, _ ) -> y) |> List.sum) / nP

                sxx =
                    pts |> List.map (\( x, _, _ ) -> (x - mx) ^ 2) |> List.sum

                sxy =
                    pts |> List.map (\( x, y, _ ) -> (x - mx) * (y - my)) |> List.sum

                slope =
                    if sxx > 0 then
                        sxy / sxx

                    else
                        0
            in
            -- the furthest above the trend (more attention than the money
            -- predicts) plus the single biggest federal recipient; points
            -- below the trend sit on the axis where labels would pile up
            (pts
                |> List.sortBy (\( x, y, _ ) -> negate (y - (my + slope * (x - mx))))
                |> List.take 5
                |> List.map (\( _, _, o ) -> o)
            )
                ++ (pts |> List.sortBy (\( x, _, _ ) -> negate x) |> List.take 1 |> List.map (\( _, _, o ) -> o))

        typeCounts =
            docs
                |> List.foldl (\d -> Dict.update d.type_ (\m -> Just (1 + Maybe.withDefault 0 m))) Dict.empty
                |> Dict.toList
                |> List.sortBy (Tuple.second >> negate)

        matrixOrgs =
            ents.orgs |> Dict.values |> List.sortBy (\o -> negate (List.length o.docs)) |> List.take 13 |> List.map .id

        docRow d =
            tr []
                [ td [ class "date" ] [ text (orDash d.date) ]
                , td [] [ swatch (typeColor d.type_) ]
                , td [ class "clipcell" ] [ a [ href (docHref d.id), title d.title ] [ text d.title ] ]
                , tdn [ text (String.fromInt d.pages) ]
                ]

        modeBtn m lbl =
            segBtn (SetActMode m) (model.actMode == m) lbl
    in
    div [ class "page terminal" ]
        [ div [ class "kpis" ]
            [ kpi "documents" (thousands (List.length docs)) "/#/docs"
            , kpi "pages" (thousands totalPages) "/#/docs?sort=pages"
            , kpi "words" (fixed 1 (toFloat totalWords / 1.0e6) ++ "M") "/#/docs"
            , kpi "people" (thousands (Dict.size ents.people)) "/#/people"
            , kpi "organizations" (thousands (Dict.size ents.orgs)) "/#/orgs"
            , kpi "header links" (thousands (List.length ents.edges)) "/#/graph"
            , kpiT "date span" (Maybe.map (\( a, b ) -> String.left 4 a ++ "–" ++ String.slice 2 4 b) span_ |> Maybe.withDefault "—") (Maybe.map (\( a, b ) -> "Dated documents run from " ++ prettyDate a ++ " to " ++ prettyDate b) span_ |> Maybe.withDefault "") "/#/timeline"
            , kpi "undated" (String.fromInt (List.length undated)) "#undated"
            , kpi "claims checked (ext.)" (if model.findings == Pending then "…" else String.fromInt (List.length externalClaims)) "/#/findings?kind=external"
            , kpi "own leads" (if model.findings == Pending then "…" else String.fromInt (List.length ownLeads)) "/#/findings?kind=new_lead"
            , kpi "✓ replicated" (String.fromInt (Dict.get "replicated" byStatus |> Maybe.withDefault 0)) "/#/findings?status=replicated"
            , kpi "✕ not supported" (String.fromInt (Dict.get "not" byStatus |> Maybe.withDefault 0)) "/#/findings?status=not"
            , kpi "leads" (String.fromInt (List.length an.leads)) "/#/leads"
            ]
        , div [ class "grid" ]
            [ panel "s8" "ACTV" "Documents per month"
                [ div [ class "seg-group" ] [ modeBtn "org" "by org", modeBtn "type" "by type", modeBtn "" "total" ] ]
                [ activity model ents model.actMode emptyFilters docs 200 ]
            , panel "s4 scroll short" "LEAD" "Leads" [ sourceTag model "leads", a [ href "/#/leads", class "hint" ] [ text "all →" ] ]
                (if List.isEmpty leads then
                    [ empty "No leads yet." ]

                 else
                    List.indexedMap (PFind.leadItem model ents False) leads
                )
            , panel "s4 flush" "ORGS" "Top organizations" [ a [ href "/#/orgs", class "hint" ] [ text "all →" ] ]
                [ tbl [ tht "Org", thn "Docs", th [] [], tht "'21–'24" ]
                    (List.map
                        (\o ->
                            tr []
                                [ td [ class "nm" ] [ swatch (catColor o.category), a [ href (orgHref ents o.id) ] [ text (clip 24 o.name) ] ]
                                , tdn [ numLink (docsHref { emptyFilters | org = o.id, sort = "date-asc" }) (String.fromInt (List.length o.docs)) ]
                                , td [ class "mcell" ] [ Chart.meter (toFloat (List.length o.docs)) maxOrg ]
                                , td [] [ Chart.spark 60 13 (qSpark o.docs) ]
                                ]
                        )
                        topOrgs
                    )
                ]
            , panel "s4 flush" "PPL" "Most-present people" [ a [ href "/#/people", class "hint" ] [ text "all →" ] ]
                [ tbl [ tht "Person", thn "Docs", th [] [], thn "Ctc" ]
                    (List.map
                        (\p ->
                            tr []
                                [ td [ class "nm" ] [ swatch (catColor (personCat ents p)), a [ href (personHref ents p.id), title (mainTitle p |> Maybe.withDefault "") ] [ text (clip 22 p.name) ] ]
                                , tdn [ numLink (docsHref { emptyFilters | person = p.id, sort = "date-asc" }) (String.fromInt (docCount p)) ]
                                , td [ class "mcell" ] [ Chart.meter (toFloat (docCount p)) maxP ]
                                , tdn [ text (metricOf model p.id |> Maybe.map (.degree >> round >> String.fromInt) |> Maybe.withDefault "") ]
                                ]
                        )
                        topPeople
                    )
                ]
            , panel "s4" "MTRX" "Org × org co-mentions" [ a [ href "/#/matrix", class "hint" ] [ text "full →" ] ]
                [ PViz.matrixSvg model ents "cooc" matrixOrgs True ]
            , panel "s4 scroll" "FIND" "Findings feed" [ a [ href "/#/findings", class "hint" ] [ text "all →" ] ]
                (case model.findings of
                    Have fs ->
                        if List.isEmpty fs then
                            [ empty "findings.json is empty." ]

                        else
                            div [ class "stackbar mini" ]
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
                                                        a [ href ("/#/findings?status=" ++ s), class ("sb-seg " ++ cls), style "width" (String.fromFloat (100 * toFloat c / toFloat (Basics.max 1 (List.length externalClaims))) ++ "%"), title (lbl ++ ": " ++ String.fromInt c) ] [ text (String.fromInt c) ]
                                                    )
                                        )
                                )
                                :: List.map
                                    (\fd ->
                                        div [ class "fline" ]
                                            [ statusChip fd.status
                                            , a [ href ("/#/findings?id=" ++ fd.id), title fd.claim ] [ text (clip 110 fd.claim) ]
                                            ]
                                    )
                                    (List.take 30 fs)

                    other ->
                        [ awaiting "findings.json" other ]
                )
            , div [ class "stack s4" ]
                [ panel "flush" "WTCH" "Watchlist terms · 2021–24" [ sourceTag model "term_series" ]
                    (if Dict.isEmpty an.termSeries then
                        [ empty
                            (if model.texts == Loading then
                                "Loading full text to count terms…"
    
                             else
                                "No term series."
                            )
                        ]
    
                     else
                        [ tbl [ tht "Term", tht "Docs / month", thn "Σ" ]
                            (List.map
                                (\t ->
                                    tr []
                                        [ td [ class "clipcell" ] [ a [ href (docsHref { emptyFilters | q = Ui.phraseQ t, sort = "date-asc" }) ] [ text t ] ]
                                        , td [] [ Chart.spark 120 14 (PFind.termSpark model t) ]
                                        , tdn [ numLink (docsHref { emptyFilters | q = Ui.phraseQ t, sort = "date-asc" }) (num (Dict.get t an.termSeries |> Maybe.map (Dict.values >> List.sum) |> Maybe.withDefault 0)) ]
                                        ]
                                )
                                watch
                            )
                        ]
                    )
                , panel "" "TYPE" "Document types" []
                    [ div [ class "bars" ]
                        (List.map
                            (\( t, c ) ->
                                a [ class "bar-row", href (docsHref { emptyFilters | docType = t }) ]
                                    [ span [ class "bl" ] [ swatch (typeColor t), text t ]
                                    , Chart.meter (toFloat c) (toFloat (List.length docs))
                                    , span [ class "bn" ] [ text (String.fromInt c) ]
                                    ]
                            )
                            (List.take 12 typeCounts)
                        )
                    ]
                ]
            , panel "s4" "MNY" "Money vs. attention" [ a [ href "/#/flow", class "hint" ] [ text "flow →" ] ]
                (if List.isEmpty mpts then
                    [ case model.eOrgs of
                        Have _ ->
                            empty "No award amounts in orgs.json yet."

                        other ->
                            awaiting "orgs.json" other
                    ]

                 else
                    [ Chart.scatter
                        { w = 420
                        , h = 200
                        , xLabel = "federal total"
                        , yLabel = "documents"
                        , fmtX = money
                        , points =
                            List.map
                                (\m ->
                                    { label = orgName ents m.org
                                    , x = m.federal
                                    , y = toFloat m.docs
                                    , color = catColor (orgCat ents m.org)
                                    , href = orgHref ents m.org
                                    , labelled = List.member m.org trendOutliers
                                    }
                                )
                                mpts
                        , go = GoTo
                        }
                    , tbl [ tht "Org", thn "USAID", thn "Federal total", thn "Docs" ]
                        (List.map
                            (\m ->
                                tr []
                                    [ td [] [ a [ href (orgHref ents m.org) ] [ text (clip 22 (orgName ents m.org)) ] ]
                                    , tdn [ text (money m.usaid) ]
                                    , tdn [ text (money m.federal) ]
                                    , tdn [ numLink (docsHref { emptyFilters | org = m.org }) (String.fromInt m.docs) ]
                                    ]
                            )
                            moneyTop
                        )
                    ]
                )
            , panel "s4 flush" "SPK" "Spikes" [ sourceTag model "spikes", a [ href "/#/leads", class "hint" ] [ text "all →" ] ]
                [ tbl [ tht "Month", tht "Who", thn "Docs", thn "z" ]
                    (List.map
                        (\s ->
                            let
                                pid =
                                    resolvePerson model ents s.entity |> Maybe.map .id |> Maybe.withDefault s.entity

                                h =
                                    if s.kind == "person" then
                                        monthDocsHref { emptyFilters | person = pid } s.month

                                    else if s.kind == "org" then
                                        monthDocsHref { emptyFilters | org = s.entity } s.month

                                    else
                                        monthDocsHref { emptyFilters | q = s.entity } s.month
                            in
                            tr []
                                [ td [ class "date" ] [ a [ href h ] [ text s.month ] ]
                                , td [ class "clipcell" ]
                                    [ if s.kind == "person" then
                                        a [ href (personHref ents pid) ] [ text (personName ents pid) ]

                                      else if s.kind == "org" then
                                        a [ href (orgHref ents s.entity) ] [ text (orgName ents s.entity) ]

                                      else
                                        a [ href h ] [ text ("“" ++ s.entity ++ "”") ]
                                    ]
                                , tdn [ numLink h (String.fromInt s.count) ]
                                , tdn [ text (fixed 1 s.z) ]
                                ]
                        )
                        (an.spikes |> List.sortBy (.z >> negate) |> List.take 12)
                    )
                ]
            , panel "s4 flush" "BRDG" "Outside contacts with most USAID reach" [ sourceTag model "external_bridges" ]
                [ tbl [ tht "Person", tht "Org", thn "USAID ctc" ]
                    (List.map
                        (\b ->
                            tr []
                                [ td [ class "clipcell" ] [ personChipId model ents b.person ]
                                , td [ class "small clipcell" ] [ text (clip 18 (orgName ents b.org)) ]
                                , tdn [ text (String.fromInt b.usaidContacts) ]
                                ]
                        )
                        (List.take 12 an.bridges)
                    )
                ]
            , panel "s4 flush" "COMM" "Communities · who clusters together" [ sourceTag model "communities", a [ href "/#/graph", class "hint" ] [ text "graph →" ] ]
                [ tbl [ th [] [], tht "Community", thn "People", tht "Distinctive orgs" ]
                    (List.map
                        (\c ->
                            tr [ title (communityTip c) ]
                                [ td [] [ swatch (communityColor model c.id) ]
                                , td [ class "clipcell" ] [ a [ href ("/#/graph?comm=" ++ c.id) ] [ text c.label ] ]
                                , tdn [ text (String.fromInt c.size) ]
                                , td [ class "small clipcell" ] [ text (c.topOrgs |> List.take 3 |> List.map (orgName ents) |> String.join ", ") ]
                                ]
                        )
                        (List.take 13 an.communities)
                    )
                ]
            , panel "s12" "LANE" "Top organizations · by month" [ a [ href "/#/timeline", class "hint" ] [ text "full →" ] ]
                [ swimlanes model (List.map (\o -> orgLane ents emptyFilters o (List.filter (\d -> List.member o d.orgs) docs)) (List.map .id (List.take 12 topOrgs))) ]
            , panel "s6 flush" "RCNT" "Latest dated documents" [ a [ href "/#/docs", class "hint" ] [ text "all →" ] ]
                [ tbl [ tht "Date", th [] [], tht "Title", thn "Pp" ] (List.map docRow recent) ]
            , panel "s6 flush" "UNDT" ("Undated documents · " ++ String.fromInt (List.length undated)) [ a [ href "/#/docs?sort=title", class "hint" ] [ text "all →" ] ]
                [ div [ id "undated" ] []
                , tbl [ tht "Date", th [] [], tht "Title", thn "Pp" ] (List.map docRow (List.take 14 (List.sortBy (.pages >> negate) undated)))
                ]
            ]
        ]

