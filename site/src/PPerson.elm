module PPerson exposing (betweenEntries, filteredPeople, personEntries, sortEntries, viewBetween, viewPeople, viewPerson)

import Chart
import Data exposing (Doc, Entities, Person)
import Dict exposing (Dict)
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
import Ui exposing (..)



-- PEOPLE LIST


filteredPeople : Model -> Entities -> List Person
filteredPeople model ents =
    let
        q =
            String.toLower (String.trim model.peopleQuery)
    in
    Dict.values ents.people
        |> List.filter (\x -> q == "" || String.contains q (String.toLower x.name) || List.any (\r -> String.contains q (String.toLower r.text)) x.roles)
        |> List.filter (\x -> model.peopleOrg == "" || List.member model.peopleOrg x.orgs)
        |> List.sortBy (docCount >> negate)


yearSpark : Model -> List String -> List Float
yearSpark model ids =
    let
        ds =
            docsFor model ids

        byQ =
            ds
                |> List.filter (\d -> String.length d.date >= 7)
                |> List.foldl (\d -> Dict.update (quarterOf d.date) (\c -> Just (1 + Maybe.withDefault 0 c))) Dict.empty
    in
    quarters |> List.map (\qq -> Dict.get qq byQ |> Maybe.withDefault 0 |> toFloat)


quarters : List String
quarters =
    List.range 2021 2024 |> List.concatMap (\y -> List.map (\qq -> String.fromInt y ++ "Q" ++ String.fromInt qq) [ 1, 2, 3, 4 ])


quarterOf : String -> String
quarterOf date =
    let
        m =
            String.slice 5 7 date |> String.toInt |> Maybe.withDefault 1
    in
    String.left 4 date ++ "Q" ++ String.fromInt ((m - 1) // 3 + 1)


viewPeople : Model -> Entities -> Html Msg
viewPeople model ents =
    let
        people =
            filteredPeople model ents

        orgOptions =
            Dict.values ents.orgs
                |> List.filter (\o -> not (List.isEmpty o.people))
                |> List.sortBy .name

        maxDocs =
            people |> List.map docCount |> List.maximum |> Maybe.withDefault 1 |> toFloat

        shown =
            if Set.member "people-all" model.showAll then
                people

            else
                List.take 200 people
    in
    div [ class "page" ]
        [ div [ class "pagehead" ]
            [ h1 [] [ text "People" ]
            , span [ class "pagesub" ] [ text (String.fromInt (List.length people) ++ " people · names from headers, titles quoted from signatures, org from email domain") ]
            ]
        , div [ class "controls" ]
            [ input [ type_ "search", placeholder (if model.mobile then "Filter by name or title…" else "Filter by name or title (e.g. \"policy\", \"advisor\")…"), value model.peopleQuery, onInput SetPeopleQuery, class "grow" ] []
            , select [ onInput SetPeopleOrg ]
                (option [ value "" ] [ text "Any organization" ]
                    :: List.map (\o -> option [ value o.id, selected (o.id == model.peopleOrg) ] [ text (o.name ++ " (" ++ String.fromInt (List.length o.people) ++ ")") ]) orgOptions
                )
            , span [ class "hint" ] [ text "j/k move · ⏎ open" ]
            ]
        , panel "flush" "PPL" "Directory" [ sourceTag model "people_metrics" ]
            [ div [ class "tw" ]
                [ table [ class "t" ]
                    [ thead []
                        [ tr []
                            [ tht "Name"
                            , th [ class "hm" ] [ text "Title (from the documents)" ]
                            , tht "Org"
                            , thn "Docs"
                            , th [ class "hm" ] []
                            , th [ class "n hm" ] [ text "Sent" ]
                            , th [ class "n hm" ] [ text "Rcvd" ]
                            , thn "Contacts"
                            , th [ class "n hm" ] [ text "PageRank" ]
                            , th [ class "n hm" ] [ text "Betw." ]
                            , th [ class "hm" ] [ text "2021–24 by qtr" ]
                            , th [ class "hm" ] [ text "First" ]
                            , th [ class "hm" ] [ text "Last" ]
                            ]
                        ]
                    , tbody []
                        (List.indexedMap
                            (\i x ->
                                let
                                    m =
                                        metricOf model x.id
                                in
                                tr [ onClick (GoTo (personHref ents x.id)), classList [ ( "clk", True ), ( "cur", i == model.cursor ) ], id ("row-" ++ String.fromInt i) ]
                                    [ td [ class "nm" ] [ swatch (catColor (personCat ents x)), a [ href (personHref ents x.id) ] [ text x.name ] ]
                                    , td [ class "small clipcell hm" ] [ text (mainTitle x |> Maybe.withDefault "") ]
                                    , td [ class "small clipcell" ] [ text (Data.orgOf ents x |> Maybe.map .name |> Maybe.withDefault "") ]
                                    , tdn [ numLink (docsHref { emptyFilters | person = x.id, sort = "date-asc" }) (String.fromInt (docCount x)) ]
                                    , td [ class "mcell hm" ] [ Chart.meter (toFloat (docCount x)) maxDocs ]
                                    , td [ class "n hm" ] [ text (String.fromInt (List.length x.sent)) ]
                                    , td [ class "n hm" ] [ text (String.fromInt (List.length x.received)) ]
                                    , tdn [ text (m |> Maybe.map (.degree >> round >> String.fromInt) |> Maybe.withDefault "") ]
                                    , td [ class "n hm" ] [ text (m |> Maybe.map (\v -> fixed 2 (v.pagerank * 1000)) |> Maybe.withDefault "") ]
                                    , td [ class "n hm" ] [ text (m |> Maybe.andThen .betweenness |> Maybe.map (fixed 3) |> Maybe.withDefault "·") ]
                                    , td [ class "hm" ] [ Chart.spark 64 14 (yearSpark model (Data.allDocs x)) ]
                                    , td [ class "date hm" ] [ text (m |> Maybe.map .first |> Maybe.withDefault "") ]
                                    , td [ class "date hm" ] [ text (m |> Maybe.map .last |> Maybe.withDefault "") ]
                                    ]
                            )
                            shown
                        )
                    ]
                ]
            , if List.length people > List.length shown then
                button [ class "more", onClick (ShowAll "people-all") ] [ text ("Show all " ++ String.fromInt (List.length people)) ]

              else
                text ""
            ]
        , p [ class "muted small" ] [ text "On a narrow screen only name, org, docs and contacts are shown; widen the window for titles, sent/received, PageRank and dates. PageRank shown ×1000. Contacts = people on shared message headers. Sparkline = documents per quarter, 2021–2024." ]
        ]



-- PERSON


badgesFor : Person -> String -> List String
badgesFor person docId =
    (if List.member docId person.sent then
        [ "sent" ]

     else
        []
    )
        ++ (if List.member docId person.received then
                [ "received" ]

            else
                []
           )
        ++ (if List.member docId person.mentionDocs then
                [ "named" ]

            else
                []
           )


personEntries : Model -> Person -> List TimelineEntry
personEntries model person =
    let
        keep d =
            case model.tlFilter of
                "sent" ->
                    List.member d.id person.sent

                "received" ->
                    List.member d.id person.received

                "named" ->
                    List.member d.id person.mentionDocs || not (List.isEmpty (contextFor model ("p:" ++ person.id) d.id))

                _ ->
                    True
    in
    docsFor model (Data.allDocs person)
        |> List.filter keep
        |> List.map (\d -> { doc = d, badges = badgesFor person d.id, quotes = [ ( "", contextFor model ("p:" ++ person.id) d.id ) ] })
        |> sortEntries


sortEntries : List TimelineEntry -> List TimelineEntry
sortEntries =
    List.sortBy
        (\e ->
            ( if e.doc.date == "" then
                1

              else
                0
            , e.doc.date
            )
        )


brokerageTip : String
brokerageTip =
    "Brokerage: how many pairs of this person's contacts never appear on a message header together, so this person is their only link in the archive. It counts pairs of people, not organizations."


rankText : Maybe Int -> String
rankText r =
    r |> Maybe.map (\x -> "#" ++ String.fromInt x) |> Maybe.withDefault "—"


viewPerson : Model -> Entities -> List Doc -> Person -> Html Msg
viewPerson model ents _ person =
    let
        nbrs =
            Dict.get person.id ents.neighbors
                |> Maybe.withDefault []
                |> List.sortBy (Tuple.second >> List.length >> negate)

        org =
            Data.orgOf ents person

        myDocs =
            docsFor model (Data.allDocs person)

        roles =
            shownRoles person

        enr =
            enrichedPerson model person.name

        m =
            metricOf model person.id

        comm =
            m |> Maybe.andThen (\x -> communityOf model x.community)

        span_ =
            dateSpan myDocs

        topOrgs =
            myDocs
                |> List.concatMap .orgs
                |> List.filter (\o -> o /= "usaid" || Data.primaryOrg person /= Just "usaid")
                |> List.foldl (\k -> Dict.update k (\c -> Just (1 + Maybe.withDefault 0 c))) Dict.empty
                |> Dict.toList
                |> List.sortBy (Tuple.second >> negate)
                |> List.take 10

        findings =
            findingsForPerson model person

        spikes =
            model.an.spikes |> List.filter (\s -> s.kind == "person" && (s.entity == person.id || matchesName s.entity person.name))

        leads =
            model.an.leads |> List.filter (\l -> List.any (\x -> x == person.id || matchesName x person.name) l.people)

        bridge =
            model.an.brokers |> List.filter (\b -> b.person == person.id || matchesName b.person person.name) |> List.head

        filterBtn val label =
            segBtn (SetTlFilter val) (model.tlFilter == val) label

        pf =
            { emptyFilters | person = person.id, sort = "date-asc" }

        entries =
            personEntries model person
        actvP sp =
            panel (sp ++ " ") "ACTV" "Activity by month · by type" [ a [ href (docsHref pf), class "hint" ] [ text "all docs →" ] ] [ activity model ents "type" pf myDocs 130 ]

        carrP sp =
            panel (sp ++ " ") "CARR" "Career & positions" [ span [ class "prov" ] [ text "people.json" ] ]
                (case enr of
                    Just e ->
                        [ if List.isEmpty e.positions then
                            empty "No public positions recorded."

                          else
                            tbl [ tht "Title", tht "Org", tht "From", tht "To", tht "" ]
                                (List.map
                                    (\ps ->
                                        tr []
                                            [ td [] [ text ps.title ]
                                            , td [] [ text ps.org ]
                                            , td [ class "date" ] [ text ps.start ]
                                            , td [ class "date" ] [ text (if ps.end == "" then "—" else ps.end) ]
                                            , td [] [ srcRef ps.source ]
                                            ]
                                    )
                                    e.positions
                                )
                        , if List.isEmpty e.affiliations then
                            text ""

                          else
                            div [ class "sub" ]
                                [ div [ class "k" ] [ text "AFFILIATIONS" ]
                                , ul [ class "plain dense" ] (List.map (\af -> li [] [ text af.org, span [ class "muted" ] [ text (" · " ++ af.type_ ++ " ") ], srcRef af.source ]) e.affiliations)
                                ]
                        , if List.isEmpty e.links then
                            text ""

                          else
                            div [ class "sub" ]
                                [ div [ class "k" ] [ text "LINKS" ]
                                , div [ class "chips" ] (List.map (\l -> a [ href l.url, target "_blank", rel "noopener noreferrer", class "chip" ] [ text (l.label ++ " ↗") ]) e.links)
                                ]
                        ]

                    Nothing ->
                        [ awaitingPeople model ]
                )

        laneP sp =
            panel (sp ++ " ") "LANE" "Orgs in their documents · by month" [ span [ class "hint" ] [ text "click a cell" ] ]
                [ swimlanes model (List.map (\( oid, _ ) -> orgLane ents pf oid (List.filter (\d -> List.member oid d.orgs) myDocs)) (List.take 9 topOrgs)) ]

        netP sp =
            panel (sp ++ " ") "NET" "Network position" [ sourceTag model "people_metrics", span [ id "net" ] [] ]
                (case m of
                    Just mm ->
                        [ tbl [ tht "Metric", thn "Value", thn "Rank" ]
                            [ tr [] [ td [] [ text "Degree (contacts)" ], tdn [ text (fixed 0 mm.degree) ], tdn [ text (rankText (rankOn model "degree" person.id)) ] ]
                            , tr [] [ td [] [ text "Weighted degree" ], tdn [ text (fixed 0 mm.weighted) ], tdn [ text (rankText (rankOn model "weighted" person.id)) ] ]
                            , tr [] [ td [] [ text "PageRank ×1000" ], tdn [ text (fixed 2 (mm.pagerank * 1000)) ], tdn [ text (rankText (rankOn model "pagerank" person.id)) ] ]
                            , tr [] [ td [] [ text "Betweenness" ], tdn [ text (mm.betweenness |> Maybe.map (fixed 4) |> Maybe.withDefault "n/a") ], tdn [ text (if mm.betweenness == Nothing then "—" else rankText (rankOn model "betweenness" person.id)) ] ]
                            , tr [ title brokerageTip ] [ td [] [ text "Brokerage (unlinked contact pairs)" ], tdn [ text (thousands (round mm.brokerage)) ], tdn [ text (rankText (rankOn model "brokerage" person.id)) ] ]
                            ]
                        , case comm of
                            Just c ->
                                div [ class "sub" ]
                                    [ div [ class "k" ] [ text ("COMMUNITY · " ++ String.fromInt c.size ++ " PEOPLE") ]
                                    , a [ href ("/graph/?comm=" ++ c.id), class "chip", title (communityTip c) ] [ swatch (communityColor model c.id), text c.label ]
                                    , div [ class "chips" ] (c.people |> List.filter ((/=) person.id) |> List.take 10 |> List.map (personChipId model ents))
                                    ]

                            Nothing ->
                                text ""
                        , case bridge of
                            Just b ->
                                div [ class "sub" ] [ div [ class "k" ] [ text "BRIDGES ORGS" ], div [ class "chips" ] (List.map (orgChipId ents) (List.take 10 b.orgsBridged)) ]

                            Nothing ->
                                text ""
                        , contactOrgs ents nbrs
                        ]

                    Nothing ->
                        [ empty "Not on any message header, so no network metrics." ]
                )

        findP sp =
            panel (sp ++ " scroll") "FIND" ("Findings naming them · " ++ String.fromInt (List.length findings)) [ span [ class "prov" ] [ text "findings.json" ] ]
                (if List.isEmpty findings then
                    [ case model.findings of
                        Have _ ->
                            empty "No public claims checked about this person yet."

                        other ->
                            awaiting "findings.json" other
                    ]

                 else
                    List.map (findingRow model) findings
                )

        spkP sp =
            panel (sp ++ " scroll") "SPK" "Spikes & leads" [ sourceTag model "spikes" ]
                (if List.isEmpty spikes && List.isEmpty leads then
                    [ empty "No unusual bursts of activity, and no leads name them." ]

                 else
                    List.map
                        (\s ->
                            a [ class "spk", href (monthDocsHref pf s.month) ]
                                [ span [ class "date" ] [ text s.month ]
                                , span [] [ text (plural s.count "doc") ]
                                , span [ class "z" ] [ text ("z " ++ fixed 1 s.z) ]
                                ]
                        )
                        spikes
                        ++ List.map (\l -> div [ class "lead-mini" ] [ span [ class "tag" ] [ text l.kind ], a [ href ("/leads/?id=" ++ l.id) ] [ text l.title ] ]) leads
                )

        egoP sp =
            panel (sp ++ " ") "EGO" ("Contacts graph · " ++ String.fromInt (List.length nbrs)) [ span [ class "hint" ] [ text "line width = shared docs" ] ]
                [ if List.isEmpty nbrs then
                    empty "Never appears on a message header with anyone else."

                  else
                    div [] [ egoGraph ents person nbrs, catLegend ]
                ]

        contP sp =
            panel (sp ++ " flush") "CONT" "Who they were in contact with" []
                [ div [ id "contacts" ] []
                , tbl [ tht "Person", tht "Org", thn "Docs", tht "" ]
                    (List.filterMap
                        (\( oid, ds ) ->
                            Dict.get oid ents.people
                                |> Maybe.map
                                    (\o ->
                                        tr []
                                            [ td [] [ personChip ents o ]
                                            , td [ class "small" ] [ text (Data.orgOf ents o |> Maybe.map .name |> Maybe.withDefault "") ]
                                            , tdn [ numLink (betweenHref person.id o.id) (String.fromInt (List.length ds)) ]
                                            , td [] [ a [ href (betweenHref person.id o.id) ] [ text "emails →" ] ]
                                            ]
                                    )
                        )
                        (List.take
                            (if Set.member "contacts" model.showAll then
                                1000

                             else
                                18
                            )
                            nbrs
                        )
                    )
                , if List.length nbrs > 18 && not (Set.member "contacts" model.showAll) then
                    button [ class "more", onClick (ShowAll "contacts") ] [ text ("Show all " ++ String.fromInt (List.length nbrs) ++ " contacts") ]

                  else
                    text ""
                ]

    in
    div [ class "page" ]
        [ crumbs [ ( "/people/", "People" ) ] person.name
        , div [ class "pagehead" ]
            [ h1 [] [ swatch (catColor (personCat ents person)), text person.name ]
            , span [ class "pagesub" ]
                [ text (mainTitle person |> Maybe.withDefault "")
                , text " "
                , case org of
                    Just o ->
                        orgChip ents o

                    Nothing ->
                        text ""
                , case comm of
                    Just c ->
                        a [ href ("/graph/?comm=" ++ c.id), class "chip", title (communityTip c) ] [ swatch (communityColor model c.id), text ("community " ++ c.label ++ " · " ++ String.fromInt c.size) ]

                    Nothing ->
                        text ""
                , case enr of
                    Just e ->
                        if e.publicFigure then
                            span [ class "tag hot" ] [ text "PUBLIC FIGURE" ]

                        else
                            text ""

                    Nothing ->
                        text ""
                ]
            ]
        , Ui.contribLine "Know something public about their work, or spot an error?" person.name (personHref ents person.id)
        , div [ class "kpis" ]
            [ kpi "documents" (String.fromInt (List.length myDocs)) (docsHref pf)
            , kpi "sent" (String.fromInt (List.length person.sent)) (docsHref pf)
            , kpi "received" (String.fromInt (List.length person.received)) (docsHref pf)
            , kpi "named in text" (String.fromInt (List.length person.mentionDocs)) (docsHref pf)
            , kpi "contacts" (String.fromInt (List.length nbrs)) "#contacts"
            , kpi "weighted degree" (m |> Maybe.map (.weighted >> round >> String.fromInt) |> Maybe.withDefault "—") ""
            , kpi "pagerank rank" (rankText (rankOn model "pagerank" person.id)) "/leads/"
            , kpi "betweenness" (m |> Maybe.andThen .betweenness |> Maybe.map (fixed 3) |> Maybe.withDefault "—") "/leads/"
            , kpiT "brokerage" (m |> Maybe.map (.brokerage >> round >> thousands) |> Maybe.withDefault "—") brokerageTip "#net"
            , kpi "first seen" (Maybe.map (Tuple.first >> String.left 7) span_ |> Maybe.withDefault "—") (Maybe.map (\( x, _ ) -> monthDocsHref pf (String.left 7 x)) span_ |> Maybe.withDefault "")
            , kpi "last seen" (Maybe.map (Tuple.second >> String.left 7) span_ |> Maybe.withDefault "—") (Maybe.map (\( _, y ) -> monthDocsHref pf (String.left 7 y)) span_ |> Maybe.withDefault "")
            , kpi "findings" (String.fromInt (List.length findings)) (if List.isEmpty findings then "" else "/findings/?q=" ++ person.name)
            ]
        , div [ class "grid" ]
            ([ panel "s5" "WHO" "Who is this" []
                [ case enr of
                    Just e ->
                        div [ class "enr" ]
                            [ if e.summary /= "" then
                                p [ class "summary" ] [ text e.summary ]

                              else
                                text ""
                            , if e.current /= "" then
                                div [ class "kv" ] [ span [ class "k" ] [ text "NOW" ], text e.current ]

                              else
                                text ""
                            ]

                    Nothing ->
                        text ""
                , if List.isEmpty roles then
                    empty "No job title appears next to this name in the documents."

                  else
                    div []
                        [ div [ class "k" ] [ text "DESCRIBED IN THE DOCUMENTS AS" ]
                        , ul [ class "roles" ]
                            (List.map
                                (\r ->
                                    li []
                                        [ strong [] [ text r.text ]
                                        , span [ class "muted" ] [ text (" ×" ++ String.fromInt r.count ++ " · first in ") ]
                                        , a [ href (docHref r.doc) ] [ text (Dict.get r.doc model.docIndex |> Maybe.map (.title >> clip 50) |> Maybe.withDefault r.doc) ]
                                        ]
                                )
                                roles
                            )
                        ]
                , div [ class "kv" ] [ span [ class "k" ] [ text "ORG" ], span [] (List.filterMap (\o -> Dict.get o ents.orgs |> Maybe.map (orgChip ents)) person.orgs |> List.intersperse (text " ")), span [ class "muted small" ] [ text " from email domain" ] ]
                , div [ class "kv" ] [ span [ class "k" ] [ text "ACTIVE" ], text (Maybe.map (\( x, y ) -> prettyDate x ++ " → " ++ prettyDate y) span_ |> Maybe.withDefault "no dated documents") ]
                , case enr of
                    Just e ->
                        div []
                            [ if e.confidence /= "" then
                                p [ class "conf" ] [ span [ class "k" ] [ text "CONFIDENCE " ], text e.confidence ]

                              else
                                text ""
                            , sourceList e.sources
                            ]

                    Nothing ->
                        awaitingPeople model
                ]
            , div [ class "stack s7" ] [ actvP "", laneP "" ]
            ]
                ++ autoRow
                    (List.filterMap identity
                        [ if enr == Nothing && model.ePeople /= Pending then
                            Nothing

                          else
                            Just carrP
                        , Just netP
                        , if List.isEmpty findings && model.findings /= Pending then
                            Nothing

                          else
                            Just findP
                        ]
                    )
                ++ [ egoP "s7"
                   , div [ class "stack s5" ]
                        (contP ""
                            :: (if List.isEmpty spikes && List.isEmpty leads then
                                    []

                                else
                                    [ spkP "" ]
                               )
                        )
                   ]
                ++ [
                   panel "s12" "TL" ("Timeline · every document they're in · " ++ String.fromInt (List.length entries))
                [ div [ class "seg-group" ] [ filterBtn "all" "All", filterBtn "sent" "Sent", filterBtn "received" "Received", filterBtn "named" "Named in text" ]
                , span [ class "hint" ] [ text "j/k ⏎" ]
                ]
                [ viewTimeline model ents ("person-tl-" ++ model.tlFilter) "No documents match this filter." entries ]
            , lookupPanel "LOOK" "Look this person up" (Lookups.personLinks person.name (Maybe.map .name org))
            , notesPanel model (Notes.personKey person.name)
                   ]
            )
        ]


{-| Contacts grouped by their org: who this person's network is made of.
-}
contactOrgs : Entities -> List ( String, List String ) -> Html Msg
contactOrgs ents nbrs =
    let
        rows =
            nbrs
                |> List.filterMap (\( pid, ds ) -> Dict.get pid ents.people |> Maybe.map (\p -> ( Data.primaryOrg p |> Maybe.withDefault "?", List.length ds )))
                |> List.foldl (\( o, n ) -> Dict.update o (\m -> Just (Maybe.withDefault ( 0, 0 ) m |> (\( c, d ) -> ( c + 1, d + n ))))) Dict.empty
                |> Dict.toList
                |> List.sortBy (\( _, ( c, _ ) ) -> negate c)
                |> List.take 8

        mx =
            rows |> List.map (\( _, ( c, _ ) ) -> c) |> List.maximum |> Maybe.withDefault 1 |> toFloat
    in
    if List.isEmpty rows then
        text ""

    else
        div [ class "sub" ]
            [ div [ class "k" ] [ text "CONTACTS BY ORG · PEOPLE / SHARED DOCS" ]
            , div [ class "bars" ]
                (List.map
                    (\( o, ( c, d ) ) ->
                        -- "?" stands for "no org on the header": there is no org page, so no href
                        a
                            ([ class "bar-row", title (String.fromInt c ++ " contacts at " ++ orgName ents o ++ ", " ++ String.fromInt d ++ " shared header docs") ]
                                ++ (if o == "?" then
                                        []

                                    else
                                        [ href (orgHref ents o) ]
                                   )
                            )
                            [ span [ class "bl" ] [ swatch (catColor (orgCat ents o)), text (orgName ents o) ]
                            , Chart.meter (toFloat c) mx
                            , span [ class "bn" ] [ text (String.fromInt c ++ "/" ++ String.fromInt d) ]
                            ]
                    )
                    rows
                )
            ]


awaitingPeople : Model -> Html msg
awaitingPeople model =
    case model.ePeople of
        Have _ ->
            p [ class "empty" ] [ text "No public-record research on this person in people.json." ]

        other ->
            awaiting "data/enriched/people.json" other



-- BETWEEN


betweenEntries : Model -> Entities -> Person -> Person -> List TimelineEntry
betweenEntries model ents px py =
    let
        headerShared =
            Dict.get px.id ents.neighbors |> Maybe.withDefault [] |> List.filter (\( o, _ ) -> o == py.id) |> List.concatMap Tuple.second

        both =
            Set.intersect (Set.fromList (Data.allDocs px)) (Set.fromList (Data.allDocs py))
                |> Set.union (Set.fromList headerShared)
                |> Set.toList

        roleIn person docId =
            if List.member docId person.sent then
                Just (person.name ++ " sent")

            else if List.member docId person.received then
                Just (person.name ++ " received")

            else
                Nothing
    in
    docsFor model both
        |> List.map
            (\d ->
                { doc = d
                , badges = List.filterMap (\x -> roleIn x d.id) [ px, py ]
                , quotes = [ ( px.name, contextFor model ("p:" ++ px.id) d.id ), ( py.name, contextFor model ("p:" ++ py.id) d.id ) ]
                }
            )
        |> sortEntries


viewBetween : Model -> Entities -> Person -> Person -> Html Msg
viewBetween model ents px py =
    let
        entries =
            betweenEntries model ents px py

        nHeader =
            List.length (List.filter (\e -> not (List.isEmpty e.badges)) entries)

        who person =
            panel "s6" "WHO" person.name
                [ a [ href (personHref ents person.id), class "hint" ] [ text "profile →" ] ]
                [ div [ class "kv" ] [ span [ class "k" ] [ text "TITLE" ], text (mainTitle person |> Maybe.withDefault "—") ]
                , div [ class "kv" ] [ span [ class "k" ] [ text "ORG" ], Data.orgOf ents person |> Maybe.map (orgChip ents) |> Maybe.withDefault (text "—") ]
                , div [ class "kv" ] [ span [ class "k" ] [ text "DOCS" ], numLink (docsHref { emptyFilters | person = person.id }) (String.fromInt (docCount person)) ]
                ]

        sharedOrgs =
            entries
                |> List.concatMap (.doc >> .orgs)
                |> List.foldl (\k -> Dict.update k (\c -> Just (1 + Maybe.withDefault 0 c))) Dict.empty
                |> Dict.toList
                |> List.sortBy (Tuple.second >> negate)
                |> List.take 8
    in
    div [ class "page" ]
        [ crumbs [ ( "/people/", "People" ), ( personHref ents px.id, px.name ) ] py.name
        , div [ class "pagehead" ] [ h1 [] [ text (px.name ++ " ↔ " ++ py.name) ] ]
        , Ui.contribLine "See a connection between them that we missed?" (px.name ++ " ↔ " ++ py.name) (betweenHref px.id py.id)
        , div [ class "kpis" ]
            [ kpi "shared documents" (String.fromInt (List.length entries)) ""
            , kpi "on the same header" (String.fromInt nHeader) ""
            , kpi "name both in text" (String.fromInt (List.length entries - nHeader)) ""
            , kpi "first" (entries |> List.filter (\e -> e.doc.date /= "") |> List.head |> Maybe.map (.doc >> .date) |> Maybe.withDefault "—") ""
            , kpi "last" (entries |> List.filter (\e -> e.doc.date /= "") |> List.reverse |> List.head |> Maybe.map (.doc >> .date) |> Maybe.withDefault "—") ""
            ]
        , div [ class "grid" ]
            [ who px
            , who py
            , panel "s8" "ACTV" "When they overlapped" [] [ activity model ents "type" emptyFilters (List.map .doc entries) 120 ]
            , panel "s4" "ORGS" "Orgs in their shared documents" []
                [ div [ class "bars" ]
                    (List.map
                        (\( o, c ) ->
                            a [ class "bar-row", href (docsHref { emptyFilters | person = px.id, org = o }) ]
                                [ span [ class "bl" ] [ swatch (catColor (orgCat ents o)), text (orgName ents o) ]
                                , Chart.meter (toFloat c) (toFloat (Basics.max 1 (List.length entries)))
                                , span [ class "bn" ] [ text (String.fromInt c) ]
                                ]
                        )
                        sharedOrgs
                    )
                ]
            , panel "s12" "TL" "Shared documents, with quotes" [ span [ class "hint" ] [ text "j/k ⏎" ] ]
                [ viewTimeline model ents "between" "No shared documents." entries ]
            ]
        ]



-- EGO GRAPH


labelDeg : Float -> Bool -> Float
labelDeg ang left =
    if left then
        ang * 180 / pi + 180

    else
        ang * 180 / pi


egoGraph : Entities -> Person -> List ( String, List String ) -> Html Msg
egoGraph ents center nbrs =
    let
        shown =
            List.take 28 nbrs

        n =
            List.length shown

        cx =
            330

        cy =
            290

        r =
            140

        maxW =
            shown |> List.map (Tuple.second >> List.length) |> List.maximum |> Maybe.withDefault 1 |> toFloat

        angle idx =
            2 * pi * (toFloat idx + 0.5) / toFloat (Basics.max 1 n) - pi / 2

        pos idx =
            ( cx + r * cos (angle idx), cy + r * sin (angle idx) )

        f =
            String.fromFloat

        spoke idx ( _, ds ) =
            let
                ( x, y ) =
                    pos idx

                w =
                    0.8 + 5 * toFloat (List.length ds) / maxW
            in
            Svg.line [ SA.x1 (f cx), SA.y1 (f cy), SA.x2 (f x), SA.y2 (f y), SA.strokeWidth (f w), SA.class "spoke" ] []

        node idx ( pid, ds ) =
            case Dict.get pid ents.people of
                Nothing ->
                    Svg.g [] []

                Just person ->
                    let
                        ( x, y ) =
                            pos idx

                        left =
                            x < cx - 1

                        lx =
                            cx + (r + 11) * cos (angle idx)

                        ly =
                            cy + (r + 11) * sin (angle idx)
                    in
                    Svg.g [ SE.onClick (GoTo (betweenHref center.id person.id)), SA.class "node" ]
                        [ Svg.title [] [ Svg.text (person.name ++ " — " ++ (Data.orgOf ents person |> Maybe.map .name |> Maybe.withDefault "?") ++ " — " ++ String.fromInt (List.length ds) ++ " shared docs. Click to read them.") ]
                        , Svg.rect [ SA.x (f (x - 5)), SA.y (f (y - 5)), SA.width "10", SA.height "10", SA.fill (catColor (personCat ents person)) ] []
                        , Svg.text_
                            [ SA.x (f lx)
                            , SA.y (f ly)
                            , SA.dominantBaseline "middle"
                            , SA.textAnchor
                                (if left then
                                    "end"

                                 else
                                    "start"
                                )
                            , SA.transform ("rotate(" ++ f (labelDeg (angle idx) left) ++ " " ++ f lx ++ " " ++ f ly ++ ")")
                            ]
                            [ Svg.text (person.name ++ " · " ++ String.fromInt (List.length ds)) ]
                        ]
    in
    div []
        [ Svg.svg [ SA.viewBox "0 0 660 580", SA.class "ego" ]
            (List.indexedMap spoke shown
                ++ List.indexedMap node shown
                ++ [ Svg.rect [ SA.x (f (cx - 9)), SA.y (f (cy - 9)), SA.width "18", SA.height "18", SA.fill (catColor (personCat ents center)), SA.class "center" ] []
                   , Svg.text_ [ SA.x (f cx), SA.y (f (cy + 26)), SA.textAnchor "middle", SA.class "center-label" ] [ Svg.text center.name ]
                   ]
            )
        , if List.length nbrs > n then
            p [ class "muted small" ] [ text ("The " ++ String.fromInt n ++ " strongest of " ++ String.fromInt (List.length nbrs) ++ " contacts. Click a name to read what they share.") ]

          else
            text ""
        ]

