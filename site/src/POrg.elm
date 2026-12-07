module POrg exposing (filteredOrgs, pairRows, orgEntries, viewMoney, viewNetwork, viewOrg, viewOrgs, viewPair)

import Chart
import Data exposing (Doc, Entities, Org)
import Dict exposing (Dict)
import Enriched
import Html exposing (..)
import Html.Attributes exposing (..)
import Html.Events exposing (..)
import Lookups
import Money
import Notes
import PPerson
import PViz
import Set
import Types exposing (..)
import Ui exposing (..)



-- ORGS LIST


filteredOrgs : Model -> Entities -> List Org
filteredOrgs model ents =
    let
        q =
            String.toLower (String.trim model.orgQuery)
    in
    Dict.values ents.orgs
        |> List.filter (\o -> q == "" || String.contains q (String.toLower o.name) || List.any (String.contains q) o.domains || String.contains q (String.toLower (Data.categoryLabel o.category)) || String.contains q o.id)
        |> List.sortBy (\o -> negate (List.length o.docs))


quarterSpark : Model -> List String -> List Float
quarterSpark model ids =
    let
        byQ =
            docsFor model ids
                |> List.filter (\d -> String.length d.date >= 7)
                |> List.foldl (\d -> Dict.update (String.left 4 d.date ++ "Q" ++ String.fromInt (((String.slice 5 7 d.date |> String.toInt |> Maybe.withDefault 1) - 1) // 3 + 1)) (\c -> Just (1 + Maybe.withDefault 0 c))) Dict.empty
    in
    List.range 2021 2024 |> List.concatMap (\y -> List.map (\qq -> Dict.get (String.fromInt y ++ "Q" ++ String.fromInt qq) byQ |> Maybe.withDefault 0 |> toFloat) [ 1, 2, 3, 4 ])


viewOrgs : Model -> Entities -> Html Msg
viewOrgs model ents =
    let
        orgs =
            filteredOrgs model ents

        funderCount o =
            Dict.get (Notes.orgKey o.id) model.notes |> Maybe.map (.funders >> List.length) |> Maybe.withDefault 0

        maxDocs =
            orgs |> List.map (.docs >> List.length) |> List.maximum |> Maybe.withDefault 1 |> toFloat
    in
    div [ class "page" ]
        [ div [ class "pagehead" ]
            [ h1 [] [ text "Organizations" ]
            , span [ class "pagesub" ] [ text (String.fromInt (List.length orgs) ++ " orgs · from email domains plus a curated list matched by name in the text · federal = USAspending prime awards: USAID + State + Other federal = Federal total") ]
            ]
        , div [ class "controls" ]
            [ input [ type_ "search", placeholder (if model.mobile then "Filter by name, domain, kind…" else "Filter by name, domain or kind (e.g. \"contractor\")…"), value model.orgQuery, onInput SetOrgQuery, class "grow" ] []
            , span [ class "hint" ] [ text "j/k move · ⏎ open" ]
            ]
        , panel "flush" "ORGS" "Directory" [ span [ class "prov" ] [ text "entities.json + orgs.json" ] ]
            [ div [ class "tw" ]
                [ table [ class "t" ]
                    [ thead []
                        [ tr []
                            [ tht "Organization"
                            , tht "Kind"
                            , thn "Docs"
                            , th [] []
                            , thn "People"
                            , tht "2021–24 by qtr"
                            , thn "USAID"
                            , thn "State"
                            , thn "Other federal"
                            , thn "Federal total"
                            , thn "Revenue (latest)"
                            , thn "Notes"
                            ]
                        ]
                    , tbody []
                        (List.indexedMap
                            (\i o ->
                                let
                                    e =
                                        enrichedOrg model o.id

                                    rev =
                                        e |> Maybe.map .financials |> Maybe.withDefault [] |> List.filter (\x -> x.revenue /= Nothing) |> List.reverse |> List.head
                                in
                                tr [ onClick (GoTo (orgHref ents o.id)), classList [ ( "clk", True ), ( "cur", i == model.cursor ) ], id ("row-" ++ String.fromInt i) ]
                                    [ td [ class "nm" ] [ swatch (catColor o.category), a [ href (orgHref ents o.id) ] [ text o.name ] ]
                                    , td [ class "small" ] [ text (Data.categoryLabel o.category) ]
                                    , tdn [ numLink (docsHref { emptyFilters | org = o.id, sort = "date-asc" }) (String.fromInt (List.length o.docs)) ]
                                    , td [ class "mcell" ] [ Chart.meter (toFloat (List.length o.docs)) maxDocs ]
                                    , tdn [ text (String.fromInt (List.length o.people)) ]
                                    , td [] [ Chart.spark 64 14 (quarterSpark model o.docs) ]
                                    , tdn [ text (Money.quiet (Money.federalCell money .usaid e)) ]
                                    , tdn [ text (Money.quiet (Money.federalCell money .state e)) ]
                                    , tdn [ text (Money.quiet (Money.federalCell money .other e)) ]
                                    , tdn [ strong [] [ text (Money.federalCell money .total e) ] ]
                                    , tdn [ text (rev |> Maybe.map (\r -> moneyM r.revenue ++ " '" ++ String.right 2 (String.fromInt r.year)) |> Maybe.withDefault "") ]
                                    , tdn
                                        [ text
                                            (if funderCount o == 0 then
                                                ""

                                             else
                                                String.fromInt (funderCount o)
                                            )
                                        ]
                                    ]
                            )
                            orgs
                        )
                    ]
                ]
            ]
        ]



-- ORG


{-| A document where someone from the org is on the message header (a real
contact), as opposed to one that only mentions the org.
-}
onHeader : Org -> Doc -> Bool
onHeader o d =
    let
        memberSet =
            Set.fromList o.people
    in
    List.any (\pid -> Set.member pid memberSet) (d.from ++ d.to)


{-| "hdr" (their staff on the header), "ment" (mentioned only) or "all".
Defaults to the interactions when there are any.
-}
orgTlMode : Model -> Org -> String
orgTlMode model o =
    case model.tlFilter of
        "org-hdr" ->
            "hdr"

        "org-ment" ->
            "ment"

        "org-all" ->
            "all"

        _ ->
            -- a pre-rendered page lists every document, as a crawler sees it
            if not model.prerendered && List.any (onHeader o) (docsFor model o.docs) then
                "hdr"

            else
                "all"


orgEntries : Model -> Org -> List TimelineEntry
orgEntries model o =
    let
        memberSet =
            Set.fromList o.people

        mode =
            orgTlMode model o

        keep d =
            case mode of
                "hdr" ->
                    onHeader o d

                "ment" ->
                    not (onHeader o d)

                _ ->
                    True
    in
    docsFor model o.docs
        |> List.filter keep
        |> List.map
            (\d ->
                { doc = d
                , badges =
                    (if List.any (\pid -> Set.member pid memberSet) d.from then
                        [ "sent by them" ]

                     else
                        []
                    )
                        ++ (if List.any (\pid -> Set.member pid memberSet) d.to && not (List.any (\pid -> Set.member pid memberSet) d.from) then
                                [ "sent to them" ]

                            else
                                []
                           )
                        ++ (if List.any (\pid -> Set.member pid memberSet) (d.from ++ d.to) then
                                []

                            else
                                [ "mentioned" ]
                           )
                , quotes = [ ( "", contextFor model ("o:" ++ o.id) d.id ) ]
                }
            )
        |> PPerson.sortEntries


viewOrg : Model -> Entities -> List Doc -> Org -> Html Msg
viewOrg model ents _ o =
    let
        members =
            o.people
                |> List.filterMap (\pid -> Dict.get pid ents.people)
                |> List.sortBy (docCount >> negate)

        memberSet =
            Set.fromList o.people

        outside =
            members
                |> List.concatMap (\m -> Dict.get m.id ents.neighbors |> Maybe.withDefault [] |> List.map (\( other, ds ) -> ( other, ( m.id, ds ) )))
                |> List.filter (\( other, _ ) -> not (Set.member other memberSet))
                |> List.foldl
                    (\( other, ( mid, ds ) ) acc ->
                        Dict.update other
                            (\cur ->
                                let
                                    ( prevDocs, prevMembers ) =
                                        Maybe.withDefault ( Set.empty, [] ) cur
                                in
                                Just ( Set.union prevDocs (Set.fromList ds), mid :: prevMembers )
                            )
                            acc
                    )
                    Dict.empty
                |> Dict.toList
                |> List.sortBy (\( _, ( ds, _ ) ) -> negate (Set.size ds))

        crossOrg =
            ents.orgPairs
                |> Dict.toList
                |> List.filterMap
                    (\( ( x, y ), es ) ->
                        if x == o.id then
                            Just ( y, es )

                        else if y == o.id then
                            Just ( x, es )

                        else
                            Nothing
                    )
                |> List.sortBy (Tuple.second >> List.length >> negate)

        myDocs =
            docsFor model o.docs

        coocs =
            model.an.cooc
                |> List.filterMap
                    (\c ->
                        if c.a == o.id then
                            Just ( c.b, c )

                        else if c.b == o.id then
                            Just ( c.a, c )

                        else
                            Nothing
                    )
                |> List.sortBy (\( _, c ) -> negate c.docs)

        entries =
            orgEntries model o

        tlMode =
            orgTlMode model o

        nHdr =
            List.length (List.filter (onHeader o) myDocs)

        span_ =
            dateSpan myDocs

        e =
            enrichedOrg model o.id

        aw =
            e |> Maybe.andThen .awards

        fins =
            e |> Maybe.map .financials |> Maybe.withDefault []

        latestRev =
            fins |> List.filter (\x -> x.revenue /= Nothing) |> List.reverse |> List.head

        parentId =
            e |> Maybe.map .parentOrg |> Maybe.withDefault ""

        parentName =
            if parentId == "" then
                ""

            else
                " (" ++ (Dict.get parentId ents.orgs |> Maybe.map .name |> Maybe.withDefault parentId) ++ ")"

        parentHref =
            if Dict.member parentId ents.orgs then
                orgHref ents parentId

            else
                "#awards"

        lobbyTotal =
            e |> Maybe.map (.lobbying >> List.filterMap .amount >> List.sum) |> Maybe.withDefault 0

        findings =
            findingsForOrg model o

        spikes =
            model.an.spikes |> List.filter (\s -> s.kind == "org" && s.entity == o.id)

        leads =
            model.an.leads |> List.filter (\l -> List.member o.id l.orgs)

        of_ =
            { emptyFilters | org = o.id, sort = "date-asc" }

        kv k v =
            if v == "" then
                text ""

            else
                div [ class "kv" ] [ span [ class "k" ] [ text k ], text v ]

        -- money panels only render when there is something in them
        hasAwards =
            case aw of
                Just x ->
                    not (List.isEmpty x.byYear && List.isEmpty x.top) || Maybe.withDefault 0 x.total > 0

                Nothing ->
                    False

        -- federal funders copied from USAspending repeat the awards panel
        funders =
            e
                |> Maybe.map .funders
                |> Maybe.withDefault []
                |> List.filter (\fu -> not (hasAwards && String.contains "usaspending" (String.toLower fu.amountText)))

        -- 0 = funding with an amount, 1 = funding without, 2 = already in the
        -- federal awards, 3 = not funding (owner, endowment, debt)
        funderClass fu =
            if Money.notFunding fu.kind then
                3

            else if fu.countedInFederal || (Money.isFederalFunder fu && hasAwards && fu.countInTotals /= Just True) then
                2

            else if fu.amount == Nothing then
                1

            else
                0

        privateSum =
            e |> Maybe.map Money.privateTotal |> Maybe.withDefault 0

        lobbying =
            e |> Maybe.map .lobbying |> Maybe.withDefault []

        -- one row per year (sum of filings), oldest first
        lobbyYears =
            lobbying
                |> List.foldl
                    (\l acc ->
                        Dict.update l.year
                            (\m ->
                                case m of
                                    Just ( amt, src ) ->
                                        Just ( addMaybe amt l.amount, src )

                                    Nothing ->
                                        Just ( l.amount, l.source )
                            )
                            acc
                    )
                    Dict.empty
                |> Dict.toList
                |> List.map (\( y, ( amt, src ) ) -> { year = y, amount = amt, source = src })

        rels =
            e |> Maybe.map .relationships |> Maybe.withDefault []

        news =
            e |> Maybe.map .news |> Maybe.withDefault []

        hasFlow =
            case e of
                Just x ->
                    List.any (\( _, v ) -> v > 0) (PViz.agencyTotals x) || List.any (\fu -> fu.amount /= Nothing && Money.counts fu) x.funders

                Nothing ->
                    False

        leaders =
            e
                |> Maybe.map .leaders
                |> Maybe.withDefault []
                |> List.foldl
                    (\ld acc ->
                        if List.any (\( n, _, _ ) -> n == ld.name) acc then
                            List.map
                                (\( n, roles, srcs ) ->
                                    if n == ld.name then
                                        ( n
                                        , if List.member ld.role roles || ld.role == "" then
                                            roles

                                          else
                                            roles ++ [ ld.role ]
                                        , if List.member ld.source srcs || ld.source == "" then
                                            srcs

                                          else
                                            srcs ++ [ ld.source ]
                                        )

                                    else
                                        ( n, roles, srcs )
                                )
                                acc

                        else
                            acc ++ [ ( ld.name, List.filter ((/=) "") [ ld.role ], List.filter ((/=) "") [ ld.source ] ) ]
                    )
                    []

        topPeopleIn =
            members |> List.take 5

        boardNames =
            e |> Maybe.map (.leaders >> List.filter .board >> List.map .name) |> Maybe.withDefault [] |> Set.fromList

        moneyPanels =
            { awd =
                if hasAwards then
                    Just
                        (\sp ->
                            panel sp "AWD" (if e |> Maybe.map Money.parentScoped |> Maybe.withDefault False then "Federal awards · recorded on the parent, not counted here" else "Federal awards by year · by agency") [ aw |> Maybe.map (.source >> srcRef) |> Maybe.withDefault (text ""), span [ class "prov" ] [ text "USAspending via orgs.json" ] ]
                                [ div [ id "awards" ] []
                                , aw |> Maybe.map awardsPanel |> Maybe.withDefault (text "")
                                ]
                        )

                else
                    Nothing
            , fin =
                if List.isEmpty fins then
                    Nothing

                else
                    Just
                        (\sp ->
                            panel sp "990" ("Form 990 financials" ++ (case fins |> List.map .entity |> List.filter ((/=) "") |> List.reverse |> List.head of
                                    Just ent ->
                                        " · " ++ ent

                                    Nothing ->
                                        ""
                                )) [ span [ class "prov" ] [ text "orgs.json" ] ]
                                [ div [ id "fin" ] [], finPanel fins ]
                        )
            , fund =
                if List.isEmpty funders then
                    Nothing

                  else
                    Just
                        (\sp ->
                            panel (sp ++ " scroll flush") "FUND" ("Funders · " ++ String.fromInt (List.length funders) ++ (if privateSum > 0 then " · private funding " ++ money privateSum else "")) [ span [ class "prov" ] [ text "orgs.json" ] ]
                                [ tbl [ tht "Funder", thn "USD", tht "Kind", tht "As reported", tht "" ]
                                    (funders
                                        |> List.sortBy (\fu -> ( funderClass fu, fu.amount |> Maybe.withDefault -1 |> negate ))
                                        |> List.map
                                            (\fu ->
                                                let
                                                    cls =
                                                        funderClass fu
                                                in
                                                tr [ classList [ ( "notfund", cls >= 2 ) ] ]
                                                    [ td [ class "fname", title fu.name ]
                                                        [ case Ui.resolveOrg ents fu.name of
                                                            Just fo ->
                                                                a [ href (orgHref ents fo.id) ] [ text fu.name ]

                                                            Nothing ->
                                                                text fu.name
                                                        ]
                                                    , tdn
                                                        [ case cls of
                                                            3 ->
                                                                span [ class "muted", title "Ownership, endowment or debt: not a grant, never added to funding totals" ] [ text (fu.amount |> Maybe.map (\v -> money v ++ " · not funding") |> Maybe.withDefault "not funding") ]

                                                            2 ->
                                                                span [ class "muted", title (if fu.amountNote /= "" then fu.amountNote else "Federal money: already counted in the USAspending awards, not added again") ] [ text ("in awards" ++ (fu.reportedUsd |> Maybe.map (\v -> " · " ++ money v) |> Maybe.withDefault "")) ]

                                                            _ ->
                                                                case ( fu.amount, fu.amountMin ) of
                                                                    ( Nothing, Just mn ) ->
                                                                        span [ class "muted", title ("Range only: at least " ++ money mn ++ "; not summed" ++ (if fu.amountBasis /= "" then " · " ++ fu.amountBasis else "")) ] [ text ("≥ " ++ money mn) ]

                                                                    _ ->
                                                                        span [ title (if fu.amountUsd /= Nothing then "amount_usd" ++ (if fu.amountBasis /= "" then " · " ++ fu.amountBasis else "") else "parsed from the prose amount") ]
                                                                            [ text (fu.amount |> Maybe.map money |> Maybe.withDefault "—") ]
                                                        ]
                                                    , td [ class "small nowrap", title fu.kind ] [ swatch (PViz.funderKindColor fu.kind), text " ", span [ class "kindl" ] [ text (clip 24 (Money.funderKindLabel fu.kind)) ] ]
                                                    , td [ class "small muted ftext", title (fu.amountText ++ (if fu.amountBasis /= "" then " · basis: " ++ fu.amountBasis else "")) ] [ text (clip 90 fu.amountText ++ (if fu.years /= "" then " · " ++ fu.years else "")) ]
                                                    , td [] [ srcRef fu.source ]
                                                    ]
                                            )
                                    )
                                ]
                        )
            , lob =
                if List.isEmpty lobbying then
                    Nothing

                  else
                    Just
                        (\sp ->
                            panel sp "LOBY" ("Lobbying · " ++ money lobbyTotal ++ " total") [ span [ class "prov" ] [ text "LDA via orgs.json" ] ]
                                [ lobbyChart lobbyYears
                                , div [ class "yrgrid" ]
                                    (List.map (\l -> span [] [ span [ class "date" ] [ text (String.fromInt l.year) ], text " ", text (moneyM l.amount), text " ", srcRef l.source ]) lobbyYears)
                                ]
                        )
            , rel =
                if List.isEmpty rels && List.isEmpty news then
                    Nothing

                  else
                    Just
                        (\sp ->
                            panel (sp ++ " scroll") "REL" ("Relationships & news · " ++ String.fromInt (List.length rels + List.length news)) [ span [ class "prov" ] [ text "orgs.json" ] ]
                                [ relList ents rels
                                , if List.isEmpty news then
                                    text ""

                                  else
                                    div [ class "sub" ]
                                        [ div [ class "k" ] [ text "NEWS" ]
                                        , ul [ class "plain dense" ]
                                            (List.map
                                                (\nw ->
                                                    li [] [ span [ class "date" ] [ text nw.date ], text " ", a [ href nw.url, target "_blank", rel "noopener noreferrer" ] [ text nw.title ], span [ class "muted small" ] [ text (" · " ++ nw.outlet) ] ]
                                                )
                                                news
                                            )
                                        ]
                                ]
                        )
            }

        findPanel sp =
            panel (sp ++ " scroll") "FIND" ("Findings naming it · " ++ String.fromInt (List.length findings)) [ span [ class "prov" ] [ text "findings.json" ] ]
                (List.map (findingRow model) findings)

        spkPanel sp =
            panel (sp ++ " scroll") "SPK" "Spikes & leads" [ sourceTag model "spikes" ]
                (List.map
                    (\s ->
                        a [ class "spk", href (monthDocsHref of_ s.month) ]
                            [ span [ class "date" ] [ text s.month ]
                            , span [] [ text (plural s.count "doc") ]
                            , span [ class "z" ] [ text ("z " ++ fixed 1 s.z) ]
                            ]
                    )
                    spikes
                    ++ List.map (\l -> div [ class "lead-mini" ] [ span [ class "tag" ] [ text l.kind ], a [ href ("/leads/?id=" ++ l.id) ] [ text l.title ] ]) leads
                )

        coPanel sp =
            panel (sp ++ " flush") "CO" "Named alongside (co-occurrence & lift)" [ sourceTag model "org_cooccurrence" ]
                [ tbl [ tht "Org", thn "Docs", th [] [], thn "Lift", tht "" ]
                    (List.map
                        (\( other, c ) ->
                            tr []
                                [ td [ class "clipcell" ] [ orgChipId ents other ]
                                , tdn [ numLink (docsHref { of_ | org2 = other }) (String.fromInt c.docs) ]
                                , td [ class "mcell" ] [ Chart.meter (toFloat c.docs) (toFloat (Basics.max 1 (List.length myDocs))) ]
                                , tdn [ text (fixed 1 c.lift ++ "×") ]
                                , td []
                                    [ if Dict.member ( Basics.min o.id other, Basics.max o.id other ) ents.orgPairs then
                                        a [ href (pairHref ents o.id other), class "hint" ] [ text "contacts →" ]

                                      else
                                        text ""
                                    ]
                                ]
                        )
                        (List.take 16 coocs)
                    )
                ]

        -- outsiders on the headers of documents that name this org: who
        -- brought it up, who heard about it
        carriers =
            myDocs
                |> List.concatMap
                    (\d ->
                        List.map (\pid -> ( pid, ( 1, 0, d.date ) )) d.from
                            ++ List.map (\pid -> ( pid, ( 0, 1, d.date ) )) (List.filter (\pid -> not (List.member pid d.from)) d.to)
                    )
                |> List.filter (\( pid, _ ) -> not (Set.member pid memberSet))
                |> List.foldl
                    (\( pid, ( sn, rc, dt ) ) ->
                        Dict.update pid
                            (\m ->
                                let
                                    ( s0, r0, f0 ) =
                                        Maybe.withDefault ( 0, 0, "" ) m
                                in
                                Just ( s0 + sn, r0 + rc, if f0 == "" || (dt /= "" && dt < f0) then dt else f0 )
                            )
                    )
                    Dict.empty
                |> Dict.toList
                |> List.sortBy (\( _, ( sn, rc, _ ) ) -> negate (sn * 2 + rc))

        carryPanel sp =
            panel (sp ++ " flush scroll") "CARRY" ("Who brought it up · " ++ String.fromInt (List.length carriers) ++ " people") [ span [ class "hint", title "People outside the org who sent or received documents that name it, ranked by sends ×2 + receipts" ] [ text "sent ×2 + received" ] ]
                [ if List.isEmpty carriers then
                    empty "None of its documents has a message header."

                  else
                    tbl [ tht "Person", tht "Org", thn "Sent", thn "Recv", tht "First" ]
                        (List.map
                            (\( pid, ( sn, rc, fst ) ) ->
                                tr []
                                    [ td [ class "clipcell" ] [ personChipId model ents pid ]
                                    , td [ class "small clipcell" ] [ text (Dict.get pid ents.people |> Maybe.andThen (Data.orgOf ents) |> Maybe.map .name |> Maybe.withDefault "") ]
                                    , tdn [ if sn > 0 then numLink (docsHref { of_ | person = pid }) (String.fromInt sn) else text "" ]
                                    , tdn [ if rc > 0 then numLink (docsHref { of_ | person = pid }) (String.fromInt rc) else text "" ]
                                    , td [ class "date" ] [ text (orDash (String.left 7 fst)) ]
                                    ]
                            )
                            (List.take 16 carriers)
                        )
                ]

        midPanels =
            List.filterMap identity
                [ Just coPanel
                , Just carryPanel
                , if List.isEmpty findings then
                    Nothing

                  else
                    Just findPanel
                , if List.isEmpty spikes && List.isEmpty leads then
                    Nothing

                  else
                    Just spkPanel
                ]
    in
    div [ class "page" ]
        [ crumbs [ ( "/orgs/", "Organizations" ) ] o.name
        , div [ class "pagehead" ]
            [ h1 [] [ swatch (catColor o.category), text o.name ]
            , span [ class "pagesub" ]
                [ text (Data.categoryLabel o.category)
                , if List.isEmpty o.domains then
                    text ""

                  else
                    text (" · " ++ String.join ", " o.domains)
                , case e of
                    Just x ->
                        if String.startsWith "http" x.website then
                            a [ href x.website, target "_blank", rel "noopener noreferrer" ] [ text (" · " ++ x.website ++ " ↗") ]

                        else
                            text ""

                    Nothing ->
                        text ""
                ]
            ]
        , Ui.contribLine "Know more about its funding, leadership or work, or spot an error?" o.name (orgHref ents o.id)
        , div [ class "kpis" ]
            ([ kpi "documents" (String.fromInt (List.length myDocs)) (docsHref of_)
             , kpi "people (email)" (String.fromInt (List.length members)) "#people"
             , kpi "outside contacts" (String.fromInt (List.length outside)) "#people"
             , kpi "first seen" (Maybe.map (Tuple.first >> String.left 7) span_ |> Maybe.withDefault "—") (Maybe.map (\( x, _ ) -> monthDocsHref of_ (String.left 7 x)) span_ |> Maybe.withDefault "")
             , kpi "last seen" (Maybe.map (Tuple.second >> String.left 7) span_ |> Maybe.withDefault "—") (Maybe.map (\( _, y ) -> monthDocsHref of_ (String.left 7 y)) span_ |> Maybe.withDefault "")
             ]
                ++ (case ( e |> Maybe.map Money.parentScoped |> Maybe.withDefault False, e |> Maybe.andThen Money.federal ) of
                        ( True, _ ) ->
                            [ kpiT "federal awards" "see parent" ("USAspending records these awards on the parent organization" ++ parentName ++ "; they are not counted here so they are not counted twice.") parentHref ]

                        ( False, Just sp ) ->
                            [ kpi "USAID" (money sp.usaid) "#awards"
                            , kpi "State" (money sp.state) "#awards"
                            , kpi "Other federal" (money sp.other) "#awards"
                            , kpiT "federal total" (money sp.total) "USAspending prime awards: USAID + State + Other federal. The same figure as /orgs/ and /flow/." "#awards"
                            ]

                        _ ->
                            []
                   )
                ++ (case latestRev of
                        Just r ->
                            [ kpi ("revenue " ++ String.fromInt r.year) (moneyM r.revenue) "#fin" ]

                        Nothing ->
                            []
                   )
                ++ (if lobbyTotal > 0 then
                        [ kpi "lobbying (total)" (money lobbyTotal) "#fin" ]

                    else
                        []
                   )
                ++ [ kpi "findings" (String.fromInt (List.length findings)) (if List.isEmpty findings then "" else "/findings/?org=" ++ o.id) ]
            )
        , div [ class "grid" ]
            ([ panel "s5 scroll" "PROF" "Profile" [ span [ class "prov" ] [ text "orgs.json + documents" ] ]
                [ case e of
                    Just x ->
                        div [ class "enr" ]
                            [ if x.summary /= "" then
                                p [ class "summary" ] [ text x.summary ]

                              else
                                text ""
                            , kv "TYPE" x.type_
                            , kv "HQ" x.hq
                            , kv "FOUNDED" x.founded
                            , kv "EIN" x.ein
                            , if List.isEmpty leaders then
                                text ""

                              else
                                div [ class "sub" ]
                                    [ div [ class "k" ] [ text "LEADERSHIP" ]
                                    , ul [ class "plain dense" ]
                                        (List.map
                                            (\( nm, roles, srcs ) ->
                                                li []
                                                    ([ leaderLink model ents nm
                                                     , if Set.member nm boardNames then
                                                        span [ class "tag" ] [ text "board" ]

                                                       else
                                                        text ""
                                                     , if List.any (\il -> il.name == nm) model.interlocks then
                                                        a [ href "/money/", class "tag hot", title "Also sits on the board or leadership of another org in the archive" ] [ text "interlock" ]

                                                       else
                                                        text ""
                                                     , span [ class "muted" ] [ text (" · " ++ String.join ", " roles ++ " ") ]
                                                     ]
                                                        ++ List.map srcRef srcs
                                                    )
                                            )
                                            leaders
                                        )
                                    ]
                            , if x.confidence /= "" then
                                p [ class "conf" ] [ span [ class "k" ] [ text "CONFIDENCE " ], text x.confidence ]

                              else
                                text ""
                            , sourceList x.sources
                            ]

                    Nothing ->
                        case model.eOrgs of
                            Have _ ->
                                div []
                                    [ div [ class "kv" ] [ span [ class "k" ] [ text "KIND" ], text (Data.categoryLabel o.category) ]
                                    , if List.isEmpty o.domains then
                                        text ""

                                      else
                                        div [ class "kv" ] [ span [ class "k" ] [ text "DOMAINS" ], text (String.join ", " o.domains) ]
                                    , div [ class "kv" ]
                                        [ span [ class "k" ] [ text "TOP PEOPLE" ]
                                        , if List.isEmpty topPeopleIn then
                                            span [ class "muted" ] [ text "nobody on a message header" ]

                                          else
                                            span [ class "chips" ] (List.map (personChip ents) topPeopleIn)
                                        ]
                                    , div [ class "kv" ] [ span [ class "k" ] [ text "MOST WITH" ], span [ class "chips" ] (List.map (Tuple.first >> orgChipId ents) (List.take 5 coocs)) ]
                                    , p [ class "muted small" ] [ text "No public-record profile for this org in orgs.json; everything here comes from the documents." ]
                                    ]

                            other ->
                                awaiting "data/enriched/orgs.json" other
                , if List.isEmpty o.descriptions then
                    text ""

                  else
                    div [ class "sub" ]
                        [ div [ class "k" ] [ text "HOW THE DOCUMENTS DESCRIBE IT" ]
                        , ul [ class "roles" ]
                            (List.map
                                (\dsc ->
                                    li []
                                        [ text "“"
                                        , strong [] [ text (o.name ++ ", " ++ dsc.text) ]
                                        , text "” "
                                        , a [ href (docHref dsc.doc), class "small" ] [ text (Dict.get dsc.doc model.docIndex |> Maybe.map (.title >> clip 50) |> Maybe.withDefault dsc.doc) ]
                                        ]
                                )
                                (List.take 6 o.descriptions)
                            )
                        ]
                ]
             , div [ class "stack s7" ]
                [ panel "" "ACTV" "Activity by month · by type" [ a [ href (docsHref of_), class "hint" ] [ text "all docs →" ] ] [ activity model ents "type" of_ myDocs 130 ]
                , panel "" "LANE" "This org and its co-mentions · by month" [ span [ class "hint" ] [ text "click a cell" ] ]
                    [ swimlanes model
                        (orgLane ents emptyFilters o.id myDocs
                            :: List.map (\( other, _ ) -> orgLane ents { emptyFilters | org2 = o.id } other (List.filter (\d -> List.member other d.orgs) myDocs)) (List.take 7 coocs)
                        )
                    ]
                ]
             ]
                ++ autoRow (moneyColumns moneyPanels)
                ++ (if hasFlow then
                        [ panel "s12" "FLOW" "Money flow: funders → org ← federal awards" [ a [ href "/flow/", class "hint" ] [ text "all orgs →" ] ]
                            [ PViz.orgFlow model ents [ o.id ] True 240 ]
                        ]

                    else
                        []
                   )
                ++ [ panel "s6 flush scroll" "PPL" ("Its people · " ++ String.fromInt (List.length members)) []
                        [ div [ id "people" ] []
                        , if List.isEmpty members then
                            empty "Nobody from this org appears on an email header; it's only mentioned in the text."

                          else
                            tbl [ tht "Person", tht "Title", thn "Docs", thn "Contacts", thn "PR×1k" ]
                                (List.map
                                    (\m ->
                                        tr []
                                            [ td [] [ personChip ents m ]
                                            , td [ class "small clipcell" ] [ text (mainTitle m |> Maybe.withDefault "") ]
                                            , tdn [ numLink (docsHref { emptyFilters | person = m.id }) (String.fromInt (docCount m)) ]
                                            , tdn [ text (metricOf model m.id |> Maybe.map (.degree >> round >> String.fromInt) |> Maybe.withDefault "") ]
                                            , tdn [ text (metricOf model m.id |> Maybe.map (\x -> fixed 2 (x.pagerank * 1000)) |> Maybe.withDefault "") ]
                                            ]
                                    )
                                    (if model.prerendered then
                                        members

                                     else
                                        List.take 40 members
                                    )
                                )
                        ]
                   , panel "s6 flush scroll" "DEAL" ("Who they dealt with (outside the org) · " ++ String.fromInt (List.length outside)) []
                        [ if List.isEmpty crossOrg then
                            text ""

                          else
                            div [ class "chips pad" ]
                                (List.filterMap
                                    (\( other, es ) -> Dict.get other ents.orgs |> Maybe.map (\oo -> a [ href (pairHref ents o.id oo.id), class "chip", title ("Every person-to-person contact between " ++ o.name ++ " and " ++ oo.name) ] [ swatch (catColor oo.category), text (oo.name ++ " · " ++ plural (List.length es) "link") ]))
                                    crossOrg
                                )
                        , if List.isEmpty outside then
                            empty "No email contacts outside the org."

                          else
                            tbl [ tht "Person", tht "Org", thn "Docs", tht "" ]
                                (List.filterMap
                                    (\( other, ( ds, mids ) ) ->
                                        Dict.get other ents.people
                                            |> Maybe.map
                                                (\x ->
                                                    tr []
                                                        [ td [] [ personChip ents x ]
                                                        , td [ class "small clipcell" ] [ text (Data.orgOf ents x |> Maybe.map .name |> Maybe.withDefault "") ]
                                                        , tdn [ text (String.fromInt (Set.size ds)) ]
                                                        , td []
                                                            [ case List.head mids of
                                                                Just mid ->
                                                                    a [ href (betweenHref mid other), class "hint" ] [ text "emails →" ]

                                                                Nothing ->
                                                                    text ""
                                                            ]
                                                        ]
                                                )
                                    )
                                    (List.take 30 outside)
                                )
                        ]
                   ]
                ++ autoRow midPanels
                ++ [ panel "s12" "TL" ("Timeline · " ++ String.fromInt (List.length entries) ++ " documents, oldest first, with the passage where it comes up") [ span [ class "hint" ] [ text "j/k ⏎" ] ]
                        [ div [ class "controls" ]
                            [ div [ class "seg-group" ]
                                [ segBtn (SetTlFilter "org-hdr") (tlMode == "hdr") ("Their staff on the header · " ++ String.fromInt nHdr)
                                , segBtn (SetTlFilter "org-ment") (tlMode == "ment") ("Mentioned only · " ++ String.fromInt (List.length myDocs - nHdr))
                                , segBtn (SetTlFilter "org-all") (tlMode == "all") ("All · " ++ String.fromInt (List.length myDocs))
                                ]
                            , a [ href (docsHref { of_ | hdr = "1" }), class "hint" ] [ text "header docs in search →" ]
                            ]
                        , viewTimeline model ents ("org-tl-" ++ tlMode) "No documents match this filter." entries
                        ]
                   , lookupPanel "LOOK" "Follow the money (external databases)" (Lookups.orgLinks o.name)
                   , notesPanel model (Notes.orgKey o.id)
                   ]
            )
        ]


addMaybe : Maybe Float -> Maybe Float -> Maybe Float
addMaybe a b =
    case ( a, b ) of
        ( Nothing, Nothing ) ->
            Nothing

        _ ->
            Just (Maybe.withDefault 0 a + Maybe.withDefault 0 b)


{-| Lobbying spend per year, oldest first, on a zero-based linear axis.
-}
lobbyChart : List { year : Int, amount : Maybe Float, source : String } -> Html Msg
lobbyChart ys =
    Chart.stacked
        { w = 420
        , h = 90
        , padL = 44
        , padR = 4
        , band = Nothing
        , xs = List.map (.year >> String.fromInt) ys
        , tick = \y -> Just y
        , series =
            [ { key = "lob"
              , label = "Lobbying"
              , color = "#d49300"
              , values = ys |> List.filterMap (\l -> l.amount |> Maybe.map (\v -> ( String.fromInt l.year, v ))) |> Dict.fromList
              }
            ]
        , href = \_ _ -> "#fin"
        , fmt = money
        , xTitle = identity
        , go = GoTo
        }


{-| A leader or board member: their person page when the name matches an
archive person, and always a search of the documents for the name.
-}
leaderLink : Model -> Entities -> String -> Html Msg
leaderLink model ents nm =
    span [ class "ldr" ]
        [ case Ui.resolvePerson model ents nm of
            Just p ->
                a [ href (personHref ents p.id), title "Person page in the archive" ] [ strong [] [ text nm ] ]

            Nothing ->
                strong [] [ text nm ]
        , a [ href (docsHref { emptyFilters | q = "\"" ++ nm ++ "\"", sort = "date-asc" }), class "hint", title ("Search the documents for \"" ++ nm ++ "\"") ] [ text " docs" ]
        ]


relList : Entities -> List Enriched.Rel -> Html Msg
relList ents rels =
    if List.isEmpty rels then
        text ""

    else
        let
            isGaveMoney r =
                String.contains "gave money to" (String.toLower r.detail)

            relRow r =
                li []
                    [ case Ui.resolveOrg ents r.name of
                        Just ro ->
                            a [ href (orgHref ents ro.id) ] [ text r.name ]

                        Nothing ->
                            strong [] [ text r.name ]
                    , span [ class "muted small" ] [ text (" " ++ clip 140 (stripName r.name r.detail) ++ " ") ]
                    , srcRef r.source
                    ]

            groups =
                rels
                    |> List.foldl (\r acc -> Dict.update (String.toLower r.type_) (\m -> Just (Maybe.withDefault [] m ++ [ r ])) acc) Dict.empty
                    |> Dict.toList
                    |> List.sortBy (Tuple.second >> List.length >> negate)
        in
        div []
            (List.map
                (\( ty, rs ) ->
                    div [ class "relgrp" ]
                        [ div [ class "k" ] [ text (String.toUpper ty ++ " · " ++ String.fromInt (List.length rs)) ]
                        , ul [ class "plain dense" ] (List.map relRow (List.filter (not << isGaveMoney) rs))
                        , case List.filter isGaveMoney rs of
                            [] ->
                                text ""

                            gm ->
                                Html.node "details"
                                    [ class "gm" ]
                                    [ Html.node "summary" [] [ text (plural (List.length gm) "LittleSis \"gave money to\" row" ++ " (no amounts) · show") ]
                                    , ul [ class "plain dense" ] (List.map relRow gm)
                                    ]
                        ]
                )
                groups
            )


{-| "Peter Thiel had a position (Director) at Meta" -> "had a position …"
-}
stripName : String -> String -> String
stripName nm d =
    if String.startsWith nm d then
        String.trimLeft (String.dropLeft (String.length nm) d)

    else
        d


awardsPanel : Enriched.Awards -> Html Msg
awardsPanel aw =
    let
        years =
            aw.byYear |> List.map (.year >> String.fromInt) |> Set.fromList |> Set.toList

        agencies =
            aw.byYear |> List.map .agency |> Set.fromList |> Set.toList

        series =
            agencies
                |> List.indexedMap
                    (\i ag ->
                        { key = ag
                        , label =
                            if ag == "" then
                                "unspecified"

                            else
                                ag
                        , color =
                            if String.contains "USAID" (String.toUpper ag) || String.contains "INTERNATIONAL DEVELOPMENT" (String.toUpper ag) then
                                "#338ced"

                            else if String.contains "STATE" (String.toUpper ag) then
                                "#9887ef"

                            else
                                nthColor (modBy 8 (i + 2))
                        , values =
                            aw.byYear
                                |> List.filter (\y -> y.agency == ag)
                                |> List.foldl (\y -> Dict.update (String.fromInt y.year) (\m -> Just (y.amount + Maybe.withDefault 0 m))) Dict.empty
                        }
                    )
    in
    div []
        [ if List.isEmpty years then
            text ""

          else
            div []
                [ Chart.stacked
                    { w = 560
                    , h = 120
                    , padL = 46
                    , padR = 4
                    , band = Nothing
                    , xs = years
                    , tick = \y -> Just y
                    , series = series
                    , href = \_ _ -> "#awards"
                    , fmt = money
                    , xTitle = identity
                    , go = GoTo
                    }
                , div [ class "legend" ] (List.map (\s -> span [] [ swatch s.color, text s.label ]) series)
                ]
        , if aw.recipientMatch /= "" then
            p [ class "conf" ] [ span [ class "k" ] [ text "RECIPIENT MATCH " ], text aw.recipientMatch ]

          else
            text ""
        , if List.isEmpty aw.top then
            text ""

          else
            tbl [ tht "Award", tht "Agency", thn "Amount", tht "Period", tht "Description" ]
                (List.map
                    (\t ->
                        tr []
                            [ td [ class "date" ]
                                [ if String.startsWith "http" t.url then
                                    a [ href t.url, target "_blank", rel "noopener noreferrer" ] [ text (clip 18 t.id ++ " ↗") ]

                                  else
                                    text (clip 18 t.id)
                                ]
                            , td [ class "small nowrap", title t.agency ] [ text (agencyShort t.agency) ]
                            , tdn [ text (money t.amount) ]
                            , td [ class "date" ] [ text (String.left 7 t.start ++ "→" ++ String.left 7 t.end) ]
                            , td [ class "small clipcell" ] [ text (clip 90 t.description) ]
                            ]
                    )
                    (List.take 8 aw.top)
                )
        ]


agencyShort : String -> String
agencyShort a =
    let
        l =
            String.toLower a
    in
    if String.contains "international development" l || l == "usaid" then
        "USAID"

    else if String.contains "global media" l then
        "USAGM"

    else if String.contains "department of state" l || l == "state" then
        "State"

    else if String.contains "defense" l then
        "DoD"

    else if String.contains "homeland" l then
        "DHS"

    else
        a |> String.replace "U.S. " "" |> String.replace "Department of the " "" |> String.replace "Department of " "" |> clip 22


finPanel : List Enriched.Fin -> Html Msg
finPanel fins =
    let
        multiEntity =
            List.length (List.filter ((/=) "") (Set.toList (Set.fromList (List.map .entity fins)))) > 1

        xs =
            List.map (.year >> String.fromInt) fins

        ser key label color get =
            { key = key
            , label = label
            , color = color
            , values = fins |> List.filterMap (\x -> get x |> Maybe.map (\v -> ( String.fromInt x.year, v ))) |> Dict.fromList
            }

        series =
            [ ser "rev" "Revenue" "#ffb000" .revenue
            , ser "exp" "Expenses" "#338ced" .expenses
            , ser "gov" "Government grants" "#00a888" .govGrants
            ]
                |> List.filter (\s -> not (Dict.isEmpty s.values))
    in
    div []
        [ Chart.line { w = 560, h = 150, xs = xs, series = series, fmt = money, href = \_ _ -> "", go = GoTo }
        , div [ class "legend" ] (List.map (\s -> span [] [ swatch s.color, text s.label ]) series)
        , if multiEntity then
            p [ class "warn" ] [ text "These filings come from more than one legal entity; the Entity column says which." ]

          else
            text ""
        , tbl ([ tht "Year" ] ++ (if multiEntity then [ tht "Entity" ] else []) ++ [ thn "Revenue", thn "Expenses", thn "Assets", thn "Gov grants", tht "" ])
            (List.map
                (\x ->
                    tr []
                        [ td [ class "date" ] [ text (String.fromInt x.year) ]
                        , if multiEntity then
                            td [ class "small clipcell", title x.entity ] [ text (if x.entity == "" then "—" else x.entity) ]

                          else
                            text ""
                        , tdn [ text (moneyM x.revenue) ]
                        , tdn [ text (moneyM x.expenses) ]
                        , tdn [ text (moneyM x.assets) ]
                        , tdn [ text (moneyM x.govGrants) ]
                        , td [] [ srcRef x.source ]
                        ]
                )
                (List.reverse fins)
            )
        ]



-- NETWORK (tables)


viewNetwork : Model -> Entities -> Html Msg
viewNetwork model ents =
    let
        pairs =
            ents.orgPairs |> Dict.toList |> List.sortBy (Tuple.second >> List.length >> negate)

        docsIn es =
            es |> List.concatMap .docs |> Set.fromList |> Set.size

        topEdges =
            ents.edges |> List.sortBy (.docs >> List.length >> negate) |> List.take 60

        maxPair =
            pairs |> List.map (Tuple.second >> List.length) |> List.maximum |> Maybe.withDefault 1 |> toFloat

        maxEdge =
            topEdges |> List.map (.docs >> List.length) |> List.maximum |> Maybe.withDefault 1 |> toFloat
    in
    div [ class "page" ]
        [ div [ class "pagehead" ]
            [ h1 [] [ text "Who talks to whom" ]
            , span [ class "pagesub" ] [ text "Two people are linked when they're on the same message header. Left: links grouped by each person's org. Right: strongest pairs." ]
            ]
        , div [ class "controls" ] [ a [ href "/graph/", class "seg" ] [ text "Graph view →" ], a [ href "/matrix/?mode=links", class "seg" ] [ text "Matrix view →" ] ]
        , div [ class "grid" ]
            [ panel "s6 flush" "OO" "Organization ↔ organization" []
                [ div [ class "tw" ]
                    [ table [ class "t" ]
                        [ thead [] [ tr [] [ tht "Org", tht "Org", thn "Person links", th [] [], thn "Docs" ] ]
                        , tbody []
                            (List.indexedMap
                                (\i ( ( x, y ), es ) ->
                                    tr [ onClick (GoTo (pairHref ents x y)), classList [ ( "clk", True ), ( "cur", i == model.cursor ) ], id ("row-" ++ String.fromInt i) ]
                                        [ td [] [ orgChipId ents x ]
                                        , td [] [ orgChipId ents y ]
                                        , tdn [ a [ href (pairHref ents x y) ] [ text (String.fromInt (List.length es)) ] ]
                                        , td [ class "mcell" ] [ Chart.meter (toFloat (List.length es)) maxPair ]
                                        , tdn [ text (String.fromInt (docsIn es)) ]
                                        ]
                                )
                                pairs
                            )
                        ]
                    ]
                ]
            , panel "s6 flush" "PP" "Strongest person ↔ person links" []
                [ tbl [ tht "Person", tht "Person", thn "Docs", th [] [] ]
                    (List.map
                        (\ed ->
                            tr [ onClick (GoTo (betweenHref ed.a ed.b)), class "clk" ]
                                [ td [] [ personChipId model ents ed.a ]
                                , td [] [ personChipId model ents ed.b ]
                                , tdn [ a [ href (betweenHref ed.a ed.b) ] [ text (String.fromInt (List.length ed.docs)) ] ]
                                , td [ class "mcell" ] [ Chart.meter (toFloat (List.length ed.docs)) maxEdge ]
                                ]
                        )
                        topEdges
                    )
                ]
            ]
        ]


{-| Person links between two orgs, oriented (x's person, y's person),
strongest first. Shared by the page and j/k navigation.
-}
pairRows : Entities -> String -> String -> List ( String, String, List String )
pairRows ents x y =
    Dict.get ( Basics.min x y, Basics.max x y ) ents.orgPairs
        |> Maybe.withDefault []
        |> List.sortBy (.docs >> List.length >> negate)
        |> List.map
            (\ed ->
                case Dict.get ed.a ents.people |> Maybe.andThen Data.primaryOrg of
                    Just oa ->
                        if oa == x then
                            ( ed.a, ed.b, ed.docs )

                        else
                            ( ed.b, ed.a, ed.docs )

                    Nothing ->
                        ( ed.a, ed.b, ed.docs )
            )


viewPair : Model -> Entities -> String -> String -> Html Msg
viewPair model ents x y =
    let
        es =
            pairRows ents x y

        oname id =
            orgName ents id

        allDocIds =
            es |> List.concatMap (\( _, _, ds ) -> ds) |> Set.fromList |> Set.toList

        coDocs =
            Dict.values model.docIndex |> List.filter (\d -> List.member x d.orgs && List.member y d.orgs)

        maxPairDocs =
            es |> List.map (\( _, _, ds ) -> List.length ds) |> List.maximum |> Maybe.withDefault 1

        emailSet =
            Set.fromList allDocIds

        coSet =
            Set.fromList (List.map .id coDocs)

        shared =
            Set.union emailSet coSet |> Set.toList |> docsFor model |> sortDocs "date-asc"

        years =
            shared |> List.filter (\d -> d.date /= "") |> List.map (.date >> String.left 4) |> Set.fromList |> Set.toList

        yr =
            if List.member model.tlFilter years then
                model.tlFilter

            else
                "all"

        inYear d =
            yr == "all" || String.left 4 d.date == yr

        sharedShown =
            List.filter inYear shared

        yearCount y_ =
            List.length (List.filter (\d -> String.left 4 d.date == y_) shared)

        -- who carried the relationship on each side
        side pick =
            es
                |> List.foldl (\( l, r, ds ) -> Dict.update (pick ( l, r )) (\m -> Just (Set.union (Set.fromList ds) (Maybe.withDefault Set.empty m)))) Dict.empty
                |> Dict.toList
                |> List.map (\( pid, ds ) -> ( pid, Set.size ds ))
                |> List.sortBy (Tuple.second >> negate)
                |> List.take 12

        sideX =
            side Tuple.first

        sideY =
            side Tuple.second

        sideBars org rows =
            let
                mx =
                    rows |> List.map Tuple.second |> List.maximum |> Maybe.withDefault 1 |> toFloat
            in
            div [ class "bars" ]
                (List.map
                    (\( pid, c ) ->
                        a [ class "bar-row", href (personHref ents pid), title (personName ents pid ++ ": on " ++ plural c "email" ++ " with " ++ oname org) ]
                            [ span [ class "bl" ] [ swatch (catColor (orgCat ents org)), text (personName ents pid) ]
                            , Chart.meter (toFloat c) mx
                            , span [ class "bn" ] [ text (String.fromInt c) ]
                            ]
                    )
                    rows
                )

        personCellT pid =
            case Dict.get pid ents.people of
                Just p ->
                    span [ class "person-line" ] [ personChip ents p, span [ class "role" ] [ text (mainTitle p |> Maybe.map (clip 46) |> Maybe.withDefault "") ] ]

                Nothing ->
                    text pid
    in
    div [ class "page" ]
        [ crumbs [ ( "/network/", "Who talks to whom" ), ( orgHref ents x, oname x ) ] (oname y)
        , div [ class "pagehead" ]
            [ h1 [] [ a [ href (orgHref ents x) ] [ text (oname x) ], text " ↔ ", a [ href (orgHref ents y) ] [ text (oname y) ] ]
            , span [ class "pagesub" ] [ text "Emails between people at the two orgs, plus documents that name both." ]
            ]
        , Ui.contribLine "See a connection between them that we missed?" (oname x ++ " ↔ " ++ oname y) (pairHref ents x y)
        , div [ class "kpis" ]
            ([ kpi "person pairs" (String.fromInt (List.length es)) "#pairs"
             , kpi "emails between them" (String.fromInt (List.length allDocIds)) "#shared"
             , kpi "docs naming both" (String.fromInt (List.length coDocs)) (docsHref { emptyFilters | org = x, org2 = y, sort = "date-asc" })
             , kpi (oname x ++ " people") (String.fromInt (es |> List.map (\( l, _, _ ) -> l) |> Set.fromList |> Set.size)) "#pairs"
             , kpi (oname y ++ " people") (String.fromInt (es |> List.map (\( _, r, _ ) -> r) |> Set.fromList |> Set.size)) "#pairs"
             ]
                ++ List.map (\y_ -> kpi ("docs in " ++ y_) (String.fromInt (yearCount y_)) (docsHref { emptyFilters | org = x, org2 = y, from = y_ ++ "-01", to = y_ ++ "-12", sort = "date-asc" })) (List.reverse years |> List.take 5 |> List.reverse)
            )
        , div [ class "grid" ]
            [ panel "s6" "EML" "Emails between them · by month" [] [ activity model ents "" emptyFilters (docsFor model allDocIds) 110 ]
            , panel "s6" "CO" "Docs naming both · by month" [ a [ href (docsHref { emptyFilters | org = x, org2 = y, sort = "date-asc" }), class "hint" ] [ text "all →" ] ] [ activity model ents "" { emptyFilters | org = x, org2 = y } coDocs 110 ]
            , panel "s3" "SIDE" ("Most active · " ++ oname x) [] [ if List.isEmpty sideX then empty "No emails." else sideBars x sideX ]
            , panel "s3" "SIDE" ("Most active · " ++ oname y) [] [ if List.isEmpty sideY then empty "No emails." else sideBars y sideY ]
            , panel "s6 flush scroll short" "DOCS" ("Shared documents · " ++ String.fromInt (List.length sharedShown))
                [ div [ class "seg-group" ] (segBtn (SetTlFilter "all") (yr == "all") "All" :: List.map (\y_ -> segBtn (SetTlFilter y_) (yr == y_) y_) years) ]
                [ div [ id "shared" ] []
                , if List.isEmpty sharedShown then
                    empty "No shared documents."

                  else
                    tbl [ tht "Date", tht "", tht "Title", tht "How", thn "Pp" ]
                        (List.map
                            (\d ->
                                tr []
                                    [ td [ class "date" ] [ text (orDash d.date) ]
                                    , td [] [ swatch (typeColor d.type_) ]
                                    , td [ class "clipcell" ] [ a [ href (docHref d.id), title d.title ] [ text d.title ] ]
                                    , td [ class "nowrap" ]
                                        [ if Set.member d.id emailSet then
                                            span [ class "badge badge-sent" ] [ text "email" ]

                                          else
                                            text ""
                                        , if Set.member d.id coSet then
                                            span [ class "badge badge-named" ] [ text "names both" ]

                                          else
                                            text ""
                                        ]
                                    , tdn [ text (String.fromInt d.pages) ]
                                    ]
                            )
                            sharedShown
                        )
                ]
            , panel "s12 flush" "PAIR" ("Who talked to whom · " ++ String.fromInt (List.length es) ++ " pairs") [ span [ class "hint" ] [ text "j/k ⏎" ] ]
                [ div [ id "pairs" ] []
                , tbl [ tht (oname x), tht (oname y), thn "Docs", th [] [], th [] [] ]
                    (List.indexedMap
                        (\i ( l, r, ds ) ->
                            tr [ onClick (GoTo (betweenHref l r)), classList [ ( "clk", True ), ( "cur", i == model.cursor ) ], id ("row-" ++ String.fromInt i) ]
                                [ td [ class "clipcell" ] [ personCellT l ]
                                , td [ class "clipcell" ] [ personCellT r ]
                                , tdn [ numLink (betweenHref l r) (String.fromInt (List.length ds)) ]
                                , td [ class "mcell" ] [ Chart.meter (toFloat (List.length ds)) (toFloat maxPairDocs) ]
                                , td [] [ a [ href (betweenHref l r), class "hint" ] [ text "emails →" ] ]
                                ]
                        )
                        es
                    )
                ]
            ]
        ]



-- MONEY TRAIL NOTEBOOK


viewMoney : Model -> Entities -> Html Msg
viewMoney model ents =
    let
        rows =
            model.notes
                |> Dict.toList
                |> List.concatMap (\( k, n ) -> List.map (\fu -> ( fu, k )) n.funders)

        byFunder =
            rows
                |> List.foldl (\( fu, k ) -> Dict.update (String.toLower fu.name) (\m -> Just (( fu, k ) :: Maybe.withDefault [] m))) Dict.empty
                |> Dict.values
                |> List.sortBy (List.length >> negate)

        entityLink k =
            if String.startsWith "org:" k then
                orgChipId ents (String.dropLeft 4 k)

            else
                let
                    nm =
                        String.dropLeft 7 k
                in
                case Ui.resolvePerson model ents nm of
                    Just x ->
                        personChip ents x

                    Nothing ->
                        text nm

        noted =
            model.notes |> Dict.filter (\_ n -> n.text /= "") |> Dict.keys
    in
    div [ class "page" ]
        [ div [ class "pagehead" ]
            [ h1 [] [ text "Money" ]
            , span [ class "pagesub" ] [ text "Funders shared across orgs, board and leadership interlocks, and your own money-trail notebook. The Sankey of the same money is on Flow (/flow/)." ]
            ]
        , div [ class "controls" ]
            [ a [ href "/flow/", class "seg" ] [ text "Flow diagram →" ]
            , a [ href "#xfnd", class "seg" ] [ text "Shared funders" ]
            , a [ href "#interlocks", class "seg" ] [ text "Interlocks" ]
            , a [ href "#notebook", class "seg" ] [ text "Your notebook" ]
            , if model.flash /= "" then
                span [ class "warn" ] [ text model.flash ]

              else
                text ""
            ]
        , div [ id "xfnd" ] []
        , sharedFunders model ents
        , div [ id "interlocks" ] []
        , interlocksPanel model ents
        , div [ id "notebook" ] []
        , if List.isEmpty byFunder then
            panel "" "NOTE" "Your notebook · nothing recorded yet" [ button [ onClick ImportNotes ] [ text "Import / merge notes…" ] ]
                [ p [] [ text "Record funders on any org or person page (Your notes & money trail panel). Good places to start:" ]
                , div [ class "chips" ]
                    (List.filterMap (\id -> Dict.get id ents.orgs |> Maybe.map (orgChip ents))
                        [ "internews", "meta", "google", "gdi", "norc", "wwcglobal", "ifes", "ndi", "ned", "freedomhouse", "zinc", "dai" ]
                    )
                ]

          else
            panel "flush" "NOTE" "Your notebook · by funder" [ button [ onClick ExportNotes ] [ text "Export notes (JSON)" ], button [ onClick ImportNotes ] [ text "Import / merge…" ] ]
                [ tbl [ tht "Funder", tht "Kind", tht "Funds (in this archive)", tht "Amounts / sources" ]
                    (List.map
                        (\grp ->
                            case grp of
                                ( fu, _ ) :: _ ->
                                    tr []
                                        [ td [] [ strong [] [ text fu.name ] ]
                                        , td [] (grp |> List.map (Tuple.first >> .kind) |> Set.fromList |> Set.toList |> List.map tag)
                                        , td [] [ div [ class "chips wide" ] (List.map (Tuple.second >> entityLink) grp) ]
                                        , td [] (List.map (\( g, _ ) -> div [] [ text g.amount, text " ", sourceLink g.source ]) grp)
                                        ]

                                [] ->
                                    text ""
                        )
                        byFunder
                    )
                ]
        , if List.isEmpty noted then
            text ""

          else
            panel "" "ENT" "Entities with notes" [] [ div [ class "chips" ] (List.map entityLink noted) ]
        ]


{-| Researched funders (orgs.json) that fund more than one org in the
archive: the overlaps a money trail is made of. Grouped by `funder_id`
(else a normalised name). Owners, endowments and debt are not funders and
are left out. Federal-agency rows show the org's award figure for that
agency instead of being added on top of it; orgs whose awards sit on a
parent say "see parent".
-}
sharedFunders : Model -> Entities -> Html Msg
sharedFunders model ents =
    case model.eOrgs of
        Have eo ->
            let
                -- per (funder, org): Ok amount | Err why-no-amount
                cellFor o e grpRows =
                    let
                        isFed =
                            List.any Money.isFederalFunder grpRows

                        inAwards =
                            List.any (\fu -> fu.countedInFederal || (Money.isFederalFunder fu && fu.countInTotals /= Just True)) grpRows

                        split =
                            Money.federal e

                        agency =
                            grpRows |> List.head |> Maybe.map (.name >> Money.agencyKey) |> Maybe.withDefault "Other federal"
                    in
                    if isFed && inAwards && Money.parentScoped e then
                        Err "see parent"

                    else if inAwards && split /= Nothing then
                        case ( agency, split ) of
                            ( "USAID", Just sp ) ->
                                Ok sp.usaid

                            ( "State Dept", Just sp ) ->
                                Ok sp.state

                            _ ->
                                Err "in awards"

                    else
                        case grpRows |> List.filter Money.counts |> List.filterMap .amount |> List.maximum of
                            Just v ->
                                Ok v

                            Nothing ->
                                Err ""

                rows =
                    eo
                        |> Dict.toList
                        |> List.filter (\( o, _ ) -> Dict.member o ents.orgs)
                        |> List.concatMap (\( o, e ) -> e.funders |> List.filter (\fu -> not (Money.notFunding fu.kind)) |> List.map (\fu -> ( Money.funderKey fu, ( fu, o ) )))
                        |> List.filter (\( k, ( fu, _ ) ) -> not (String.contains "aggregate" (String.toLower fu.name)) && k /= "")
                        |> List.foldl (\( k, v ) -> Dict.update k (\m -> Just (v :: Maybe.withDefault [] m))) Dict.empty
                        |> Dict.values
                        |> List.map
                            (\grp ->
                                let
                                    orgs =
                                        grp |> List.map Tuple.second |> Set.fromList |> Set.toList

                                    cells =
                                        orgs
                                            |> List.map
                                                (\o ->
                                                    ( o
                                                    , case Dict.get o eo of
                                                        Just e ->
                                                            cellFor o e (grp |> List.filter (\( _, o2 ) -> o2 == o) |> List.map Tuple.first)

                                                        Nothing ->
                                                            Err ""
                                                    )
                                                )
                                in
                                ( grp, cells )
                            )
                        |> List.filter (\( _, cells ) -> List.length cells >= 2)
                        |> List.sortBy (\( _, cells ) -> ( negate (List.length cells), negate (cells |> List.filterMap (Tuple.second >> Result.toMaybe) |> List.sum) ))
            in
            panel "flush" "XFND" ("Funders shared across orgs · " ++ String.fromInt (List.length rows)) [ span [ class "prov" ] [ text "orgs.json" ], a [ href "/flow/", class "hint" ] [ text "flow →" ] ]
                [ p [ class "muted small pad" ] [ text "One row per funder (funder_id). Federal agencies show each org's USAspending award from that agency, never added on top of it; owners, endowments and debt are not funding and are left out; Σ adds one figure per org." ]
                , if List.isEmpty rows then
                    empty "No funder appears on two orgs yet."

                  else
                    tbl [ tht "Funder", th [ class "hm" ] [ text "Kind" ], thn "Orgs", thn "Σ USD", tht "Funds" ]
                        (List.map
                            (\( grp, cells ) ->
                                case grp of
                                    ( fu, _ ) :: _ ->
                                        let
                                            kinds =
                                                grp |> List.map (Tuple.first >> .kind) |> List.filter ((/=) "") |> Set.fromList |> Set.toList
                                        in
                                        tr []
                                            [ td [ class "fname", title fu.name ]
                                                [ case Ui.resolveOrg ents fu.name of
                                                    Just fo ->
                                                        a [ href (orgHref ents fo.id) ] [ text fu.name ]

                                                    Nothing ->
                                                        strong [] [ text fu.name ]
                                                ]
                                            , td [ class "small hm" ] (List.map (\k -> span [ class "kindl nowrap" ] [ swatch (PViz.funderKindColor k), text (" " ++ k) ]) kinds)
                                            , tdn [ text (String.fromInt (List.length cells)) ]
                                            , tdn [ text (cells |> List.filterMap (Tuple.second >> Result.toMaybe) |> List.sum |> (\v -> if v > 0 then money v else "—")) ]
                                            , td []
                                                [ div [ class "chips wide" ]
                                                    (List.map
                                                        (\( o, c ) ->
                                                            a [ href (orgHref ents o), class "chip", title (grp |> List.filter (\( _, o2 ) -> o2 == o) |> List.map (Tuple.first >> .amountText) |> String.join " | ") ]
                                                                [ swatch (catColor (orgCat ents o))
                                                                , text
                                                                    (orgName ents o
                                                                        ++ (case c of
                                                                                Ok v ->
                                                                                    if v > 0 then
                                                                                        " · " ++ money v

                                                                                    else
                                                                                        ""

                                                                                Err why ->
                                                                                    if why == "" then
                                                                                        ""

                                                                                    else
                                                                                        " · " ++ why
                                                                           )
                                                                    )
                                                                ]
                                                        )
                                                        cells
                                                    )
                                                ]
                                            ]

                                    [] ->
                                        text ""
                            )
                            (List.take 80 rows)
                        )
                ]

        other ->
            panel "" "XFND" "Funders shared across orgs" [] [ awaiting "data/enriched/orgs.json" other ]


{-| People on the board or leadership of two or more orgs (orgs.json
`interlocks`, else leaders whose names match across orgs).
-}
interlocksPanel : Model -> Entities -> Html Msg
interlocksPanel model ents =
    case model.eOrgs of
        Have eo ->
            let
                fromFile =
                    model.interlocks |> List.filter (\il -> List.length il.orgs >= 2)

                derived =
                    eo
                        |> Dict.toList
                        |> List.concatMap (\( o, e ) -> List.map (\ld -> ( String.toLower (String.trim ld.name), ( ld, o ) )) e.leaders)
                        |> List.foldl (\( k, v ) -> Dict.update k (\m -> Just (v :: Maybe.withDefault [] m))) Dict.empty
                        |> Dict.values
                        |> List.filterMap
                            (\grp ->
                                case grp of
                                    ( ld, _ ) :: _ ->
                                        if (grp |> List.map Tuple.second |> Set.fromList |> Set.size) >= 2 then
                                            Just { name = ld.name, matchBasis = "same name (derived)", orgs = List.map (\( l, o ) -> { id = o, role = l.role, source = l.source, board = l.board }) grp }

                                        else
                                            Nothing

                                    [] ->
                                        Nothing
                            )

                rows =
                    (if List.isEmpty fromFile then
                        derived

                     else
                        fromFile
                    )
                        |> List.sortBy (\il -> ( negate (List.length il.orgs), il.name ))
            in
            panel "flush" "ILCK" ("Board & leadership interlocks · " ++ String.fromInt (List.length rows)) [ span [ class "prov" ] [ text "orgs.json" ] ]
                [ if List.isEmpty rows then
                    empty "No person sits on two orgs' boards or leadership in orgs.json."

                  else
                    tbl [ tht "Person", thn "Orgs", tht "Seats (org · role)", tht "Match" ]
                        (List.map
                            (\il ->
                                tr []
                                    [ td [ class "nowrap" ] [ leaderLink model ents il.name ]
                                    , tdn [ text (String.fromInt (List.length il.orgs)) ]
                                    , td []
                                        [ div [ class "seats" ]
                                            (List.map
                                                (\io ->
                                                    span [ class "seat" ]
                                                        [ orgChipId ents io.id
                                                        , if io.board then
                                                            span [ class "tag" ] [ text "board" ]

                                                          else
                                                            text ""
                                                        , span [ class "small muted" ] [ text (" " ++ clip 70 io.role ++ " ") ]
                                                        , srcRef io.source
                                                        ]
                                                )
                                                il.orgs
                                            )
                                        ]
                                    , td [ class "small muted" ] [ text il.matchBasis ]
                                    ]
                            )
                            rows
                        )
                ]

        other ->
            panel "" "ILCK" "Board & leadership interlocks" [] [ awaiting "data/enriched/orgs.json" other ]


{-| Group the optional money panels into columns: the awards chart, a stack
of the small ones (990, funders, lobbying), and relationships. Empty ones
are already Nothing, so nothing renders as an empty box.
-}
moneyColumns :
    { awd : Maybe (String -> Html Msg)
    , fin : Maybe (String -> Html Msg)
    , fund : Maybe (String -> Html Msg)
    , lob : Maybe (String -> Html Msg)
    , rel : Maybe (String -> Html Msg)
    }
    -> List (String -> Html Msg)
moneyColumns m =
    let
        ( lead, smalls ) =
            case m.awd of
                Just a ->
                    ( Just a, List.filterMap identity [ m.fin, m.fund, m.lob ] )

                Nothing ->
                    ( m.fin, List.filterMap identity [ m.fund, m.lob ] )

        stackOf ps =
            case ps of
                [] ->
                    Nothing

                [ one ] ->
                    Just one

                many ->
                    Just (\sp -> div [ class ("stack " ++ sp) ] (List.map (\p -> p "") many))
    in
    case ( lead, smalls ) of
        -- a lone small panel sits under the big one instead of beside it
        ( Just l, [ one ] ) ->
            List.filterMap identity [ stackOf [ l, one ], m.rel ]

        _ ->
            List.filterMap identity [ lead, stackOf smalls, m.rel ]
