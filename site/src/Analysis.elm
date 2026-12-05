module Analysis exposing
    ( Analysis
    , Bridge
    , Broker
    , Community
    , Cooc
    , Lead
    , Metric
    , MoneyAtt
    , Month
    , Spike
    , TermScore
    , decoder
    , defaultWatchlist
    , empty
    , fallback
    , labelCommunities
    , linkDomain
    , shortOrgName
    , merge
    , monthsSpan
    , termSeriesFromTexts
    )

{-| analysis.json (network metrics, communities, term trends, spikes, leads),
plus a client-side fallback that computes what it can from docs and entities
while that file is missing.
-}

import Data exposing (Doc, Entities, Person)
import Dec
import Dict exposing (Dict)
import Json.Decode as D exposing (Decoder)
import Search
import Set exposing (Set)


type alias Metric =
    { degree : Float
    , weighted : Float
    , betweenness : Maybe Float
    , pagerank : Float
    , community : String
    , brokerage : Float
    , first : String
    , last : String
    }


type alias Community =
    { id : String
    , label : String
    , size : Int
    , people : List String
    , topOrgs : List String
    , topTerms : List String
    }


type alias Month =
    { month : String, docs : Int, byType : Dict String Int, byOrg : Dict String Int }


type alias TermScore =
    { term : String, score : Float }


type alias Cooc =
    { a : String, b : String, docs : Int, docIds : List String, lift : Float }


type alias Spike =
    { month : String, entity : String, kind : String, count : Int, z : Float, docs : List String }


type alias MoneyAtt =
    { org : String, usaid : Float, federal : Float, docCount : Int, people : Int }


type alias Broker =
    { person : String, betweenness : Float, orgsBridged : List String, nBridged : Int }


type alias Bridge =
    { person : String, org : String, usaidContacts : Int, docs : List String, nDocs : Int }


type alias Lead =
    { id : String
    , title : String
    , detail : String
    , score : Float
    , kind : String
    , evidence : List String
    , people : List String
    , orgs : List String
    }


type alias Analysis =
    { generated : String
    , metrics : Dict String Metric
    , communities : List Community
    , monthly : List Month
    , termsOverall : List TermScore
    , termsByQuarter : Dict String (List TermScore)
    , termSeries : Dict String (Dict String Float)
    , watchlist : List String
    , cooc : List Cooc
    , pairsMonthly : Dict String (Dict String Float)
    , spikes : List Spike
    , money : List MoneyAtt
    , brokers : List Broker
    , bridges : List Bridge
    , leads : List Lead

    -- which fields came from analysis.json (the rest are computed in the browser)
    , fromFile : Set String

    -- precomputed 1-based ranks, metric key -> person id -> rank. Empty in the
    -- browser (Ui.rankOn ranks against `metrics`); pre-rendered pages carry
    -- just their person's ranks instead of everyone's metrics.
    , ranks : Dict String (Dict String Int)
    }


empty : Analysis
empty =
    { generated = ""
    , metrics = Dict.empty
    , communities = []
    , monthly = []
    , termsOverall = []
    , termsByQuarter = Dict.empty
    , termSeries = Dict.empty
    , watchlist = []
    , cooc = []
    , pairsMonthly = Dict.empty
    , spikes = []
    , money = []
    , brokers = []
    , bridges = []
    , leads = []
    , fromFile = Set.empty
    , ranks = Dict.empty
    }



-- DECODER


andMap : Decoder a -> Decoder (a -> b) -> Decoder b
andMap =
    D.map2 (|>)


{-| A count that might be given as a number or as the list itself.
-}
countAndIds : String -> Decoder ( Int, List String )
countAndIds name =
    Dec.opt name
        (D.oneOf
            [ D.list Dec.anyText |> D.map (\l -> ( List.length l, l ))
            , Dec.int |> D.map (\n -> ( n, [] ))
            ]
        )
        ( 0, [] )


idText : Decoder String
idText =
    D.oneOf [ Dec.anyText, D.field "id" Dec.anyText, D.field "org" Dec.anyText, D.field "term" Dec.anyText ]


nameList : String -> Decoder (List String)
nameList name =
    Dec.optList name
        (D.oneOf
            [ D.string
            , D.field "term" D.string
            , D.field "org" D.string
            , D.field "id" D.string
            , D.field "name" D.string
            , D.index 0 D.string
            ]
        )


metricDec : Decoder Metric
metricDec =
    D.map8 Metric
        (Dec.opt "degree" Dec.float 0)
        (Dec.opt "weighted_degree" Dec.float 0)
        (Dec.opt "betweenness" Dec.maybeFloat Nothing)
        (Dec.opt "pagerank" Dec.float 0)
        (Dec.opt "community" idText "")
        (Dec.opt "brokerage" Dec.float 0)
        (Dec.optStr "first")
        (Dec.optStr "last")


communityDec : Decoder Community
communityDec =
    D.map6 Community
        (Dec.opt "id" idText "")
        (Dec.optStr "label")
        (Dec.opt "size" Dec.int 0)
        (nameList "people")
        (nameList "top_orgs")
        (nameList "top_terms")


intDict : Decoder (Dict String Int)
intDict =
    D.oneOf [ D.dict Dec.int, D.succeed Dict.empty ]


floatDict : Decoder (Dict String Float)
floatDict =
    D.oneOf [ D.dict Dec.float, D.succeed Dict.empty ]


termScore : Decoder TermScore
termScore =
    D.oneOf
        [ D.map2 TermScore (Dec.optStr "term") (D.oneOf [ D.field "score" Dec.float, D.field "count" Dec.float, D.succeed 0 ])
        , D.string |> D.map (\s -> TermScore s 0)
        ]


lenientDict : Decoder a -> Decoder (Dict String a)
lenientDict dec =
    D.oneOf
        [ D.dict (D.oneOf [ D.map Just dec, D.succeed Nothing ]) |> D.map (Dict.foldl (\k v acc -> Maybe.map (\x -> Dict.insert k x acc) v |> Maybe.withDefault acc) Dict.empty)
        , D.succeed Dict.empty
        ]


decoder : Decoder Analysis
decoder =
    D.succeed Analysis
        |> andMap (Dec.optStr "generated")
        |> andMap (Dec.opt "people_metrics" (lenientDict metricDec) Dict.empty)
        |> andMap (Dec.optList "communities" communityDec)
        |> andMap
            (Dec.optList "monthly"
                (D.map4 Month (Dec.optStr "month") (Dec.opt "docs" Dec.int 0) (Dec.opt "by_type" intDict Dict.empty) (Dec.opt "by_org" intDict Dict.empty))
                |> D.map (List.filter (\m -> m.month /= "") >> List.sortBy .month)
            )
        |> andMap (D.oneOf [ D.at [ "terms", "overall" ] (Dec.list termScore), D.succeed [] ])
        |> andMap (D.oneOf [ D.at [ "terms", "by_quarter" ] (lenientDict (Dec.list termScore)), D.succeed Dict.empty ])
        |> andMap (Dec.opt "term_series" (lenientDict floatDict) Dict.empty)
        |> andMap (nameList "watchlist")
        |> andMap
            (Dec.optList "org_cooccurrence"
                (D.map4 (\a b ( n, ids ) l -> Cooc a b n ids l)
                    (Dec.optStr "a")
                    (Dec.optStr "b")
                    (countAndIds "docs")
                    (Dec.opt "lift" Dec.float 0)
                )
            )
        |> andMap (Dec.opt "org_pairs_monthly" (lenientDict floatDict) Dict.empty)
        |> andMap
            (Dec.optList "spikes"
                (D.map6 (\m e k c z ( _, ids ) -> Spike m e k c z ids)
                    (Dec.optStr "month")
                    (Dec.opt "entity" idText "")
                    (Dec.optStr "kind")
                    (Dec.opt "count" Dec.int 0)
                    (Dec.opt "z" Dec.float 0)
                    (countAndIds "docs")
                )
            )
        |> andMap
            (Dec.optList "money_vs_attention"
                (D.map5 MoneyAtt
                    (Dec.opt "org" idText "")
                    (Dec.opt "usaid_awards" Dec.float 0)
                    (Dec.opt "federal_awards" Dec.float 0)
                    (Dec.opt "doc_count" Dec.int 0)
                    (Dec.opt "people" Dec.int 0)
                )
            )
        |> andMap
            (Dec.optList "brokers"
                (D.map3 (\p b ( n, ids ) -> Broker p b ids n)
                    (Dec.opt "person" idText "")
                    (Dec.opt "betweenness" Dec.float 0)
                    (countAndIds "orgs_bridged")
                )
            )
        |> andMap
            (Dec.optList "external_bridges"
                (D.map4 (\p o ( c, _ ) ( n, ids ) -> Bridge p o c ids n)
                    (Dec.opt "person" idText "")
                    (Dec.opt "org" idText "")
                    (countAndIds "usaid_contacts")
                    (countAndIds "docs")
                )
            )
        |> andMap
            (Dec.optList "leads"
                (D.map8 Lead
                    (Dec.optStr "id")
                    (Dec.optStr "title")
                    (Dec.optStr "detail")
                    (Dec.opt "score" Dec.float 0)
                    (Dec.optStr "kind")
                    (Dec.optList "evidence_docs" Dec.anyText)
                    (D.oneOf [ D.at [ "entities", "people" ] (Dec.list Dec.anyText), D.succeed [] ])
                    (D.oneOf [ D.at [ "entities", "orgs" ] (Dec.list Dec.anyText), D.succeed [] ])
                )
            )
        |> andMap (D.succeed Set.empty)
        |> andMap (D.succeed Dict.empty)


{-| Prefer analysis.json field by field; fall back to the computed value where
the file is missing or that field is empty.
-}
merge : Maybe Analysis -> Analysis -> Analysis
merge mFile fb =
    case mFile of
        Nothing ->
            fb

        Just f ->
            let
                pickL name a b used =
                    if List.isEmpty a then
                        ( b, used )

                    else
                        ( a, Set.insert name used )

                pickD name a b used =
                    if Dict.isEmpty a then
                        ( b, used )

                    else
                        ( a, Set.insert name used )

                ( metrics, u1 ) =
                    pickD "people_metrics" f.metrics fb.metrics Set.empty

                ( communities, u2 ) =
                    pickL "communities" f.communities fb.communities u1

                ( monthly, u3 ) =
                    pickL "monthly" f.monthly fb.monthly u2

                ( termsOverall, u4 ) =
                    pickL "terms" f.termsOverall fb.termsOverall u3

                ( termSeries, u5 ) =
                    pickD "term_series" f.termSeries fb.termSeries u4

                ( watchlist, u6 ) =
                    pickL "watchlist" f.watchlist fb.watchlist u5

                ( cooc, u7 ) =
                    pickL "org_cooccurrence" f.cooc fb.cooc u6

                ( spikes, u8 ) =
                    pickL "spikes" f.spikes fb.spikes u7

                ( money, u9 ) =
                    pickL "money_vs_attention" f.money fb.money u8

                ( brokers, u10 ) =
                    pickL "brokers" f.brokers fb.brokers u9

                ( bridges, u11 ) =
                    pickL "external_bridges" f.bridges fb.bridges u10

                ( leads, u12 ) =
                    pickL "leads" f.leads fb.leads u11

                ( pairsMonthly, u13 ) =
                    pickD "org_pairs_monthly" f.pairsMonthly fb.pairsMonthly u12

                ( byQuarter, u14 ) =
                    pickD "terms_by_quarter" f.termsByQuarter fb.termsByQuarter u13
            in
            { generated = f.generated
            , metrics = metrics
            , communities = communities
            , monthly = monthly
            , termsOverall = termsOverall
            , termsByQuarter = byQuarter
            , termSeries = termSeries
            , watchlist = watchlist
            , cooc = cooc
            , pairsMonthly = pairsMonthly
            , spikes = spikes
            , money = money
            , brokers = brokers
            , bridges = bridges
            , leads = leads
            , fromFile = u14
            , ranks = f.ranks
            }



-- FALLBACK (computed in the browser)


inc : comparable -> Int -> Dict comparable Int -> Dict comparable Int
inc k n =
    Dict.update k (\m -> Just (n + Maybe.withDefault 0 m))


monthsSpan : String -> String -> List String
monthsSpan from to =
    let
        parse s =
            case String.split "-" s of
                y :: m :: _ ->
                    ( String.toInt y |> Maybe.withDefault 2020, String.toInt m |> Maybe.withDefault 1 )

                _ ->
                    ( 2020, 1 )

        ( y0, m0 ) =
            parse from

        ( y1, m1 ) =
            parse to

        total =
            (y1 - y0) * 12 + (m1 - m0)

        fmt k =
            let
                y =
                    y0 + (m0 - 1 + k) // 12

                m =
                    modBy 12 (m0 - 1 + k) + 1
            in
            String.fromInt y
                ++ (if m < 10 then
                        "-0"

                    else
                        "-"
                   )
                ++ String.fromInt m
    in
    List.map fmt (List.range 0 (Basics.max 0 total))


fallback : List Doc -> Entities -> Analysis
fallback docs ents =
    let
        monthly =
            computeMonthly docs

        metrics =
            computeMetrics docs ents

        communities =
            computeCommunities ents metrics

        cooc =
            computeCooc docs

        spikes =
            computeSpikes docs ents

        brokers =
            metrics
                |> Dict.toList
                |> List.map
                    (\( pid, m ) ->
                        let
                            orgs =
                                neighborOrgs ents pid
                        in
                        Broker pid m.brokerage orgs (List.length orgs)
                    )
                |> List.filter (\b -> b.nBridged >= 3)
                |> List.sortBy (\b -> ( negate b.nBridged, negate (Dict.get b.person metrics |> Maybe.map .weighted |> Maybe.withDefault 0) ))
                |> List.take 40

        bridges =
            computeBridges ents
    in
    { empty
        | metrics = metrics
        , communities = communities
        , monthly = monthly
        , cooc = cooc
        , spikes = spikes
        , brokers = brokers
        , bridges = bridges
        , watchlist = defaultWatchlist
        , leads = computeLeads ents spikes cooc bridges
    }


computeMonthly : List Doc -> List Month
computeMonthly docs =
    docs
        |> List.filter (\d -> String.length d.date >= 7)
        |> List.foldl
            (\d acc ->
                let
                    m =
                        String.left 7 d.date
                in
                Dict.update m
                    (\cur ->
                        let
                            x =
                                Maybe.withDefault (Month m 0 Dict.empty Dict.empty) cur
                        in
                        Just
                            { x
                                | docs = x.docs + 1
                                , byType = inc d.type_ 1 x.byType
                                , byOrg = List.foldl (\o -> inc o 1) x.byOrg d.orgs
                            }
                    )
                    acc
            )
            Dict.empty
        |> Dict.values


neighborOrgs : Entities -> String -> List String
neighborOrgs ents pid =
    let
        own =
            Dict.get pid ents.people |> Maybe.andThen Data.primaryOrg
    in
    Dict.get pid ents.neighbors
        |> Maybe.withDefault []
        |> List.filterMap (\( o, _ ) -> Dict.get o ents.people |> Maybe.andThen Data.primaryOrg)
        |> List.filter (\o -> Just o /= own)
        |> Set.fromList
        |> Set.toList


computeMetrics : List Doc -> Entities -> Dict String Metric
computeMetrics docs ents =
    let
        dates =
            docs |> List.map (\d -> ( d.id, d.date )) |> Dict.fromList

        adj : Dict String (List ( String, Float ))
        adj =
            ents.neighbors |> Dict.map (\_ l -> List.map (\( o, ds ) -> ( o, toFloat (List.length ds) )) l)

        wdeg =
            adj |> Dict.map (\_ l -> List.sum (List.map Tuple.second l))

        ids =
            Dict.keys ents.people

        n =
            toFloat (Basics.max 1 (List.length ids))

        prStep pr =
            ids
                |> List.map
                    (\v ->
                        let
                            s =
                                Dict.get v adj
                                    |> Maybe.withDefault []
                                    |> List.map
                                        (\( u, w ) ->
                                            Maybe.withDefault 0 (Dict.get u pr) * w / Basics.max 1 (Maybe.withDefault 1 (Dict.get u wdeg))
                                        )
                                    |> List.sum
                        in
                        ( v, 0.15 / n + 0.85 * s )
                    )
                |> Dict.fromList

        pagerank =
            List.foldl (\_ pr -> prStep pr) (Dict.fromList (List.map (\i -> ( i, 1 / n )) ids)) (List.range 1 25)

        span p =
            let
                ds =
                    (p.headerDocs ++ p.mentionDocs) |> List.filterMap (\d -> Dict.get d dates) |> List.filter ((/=) "") |> List.sort
            in
            ( List.head ds |> Maybe.withDefault "", List.head (List.reverse ds) |> Maybe.withDefault "" )

        labels =
            labelPropagation ids adj
    in
    ents.people
        |> Dict.map
            (\pid p ->
                let
                    ( first, last ) =
                        span p
                in
                { degree = toFloat (List.length (Dict.get pid adj |> Maybe.withDefault []))
                , weighted = Dict.get pid wdeg |> Maybe.withDefault 0
                , betweenness = Nothing
                , pagerank = Dict.get pid pagerank |> Maybe.withDefault 0
                , community = Dict.get pid labels |> Maybe.withDefault pid
                , brokerage = toFloat (List.length (neighborOrgs ents pid))
                , first = first
                , last = last
                }
            )


{-| Weighted label propagation, deterministic order. Edge weights are damped
(sqrt) so one very busy pair can't swallow everything.
-}
labelPropagation : List String -> Dict String (List ( String, Float )) -> Dict String String
labelPropagation ids adj =
    let
        round_ labels =
            List.foldl
                (\v acc ->
                    case Dict.get v adj of
                        Nothing ->
                            acc

                        Just [] ->
                            acc

                        Just nbrs ->
                            let
                                tally =
                                    List.foldl
                                        (\( u, w ) t ->
                                            Dict.update (Dict.get u acc |> Maybe.withDefault u) (\m -> Just (sqrt w + Maybe.withDefault 0 m)) t
                                        )
                                        Dict.empty
                                        nbrs

                                best =
                                    Dict.foldl
                                        (\lab w ( bl, bw ) ->
                                            if w > bw + 1.0e-9 then
                                                ( lab, w )

                                            else
                                                ( bl, bw )
                                        )
                                        ( Dict.get v acc |> Maybe.withDefault v, 0 )
                                        tally
                            in
                            Dict.insert v (Tuple.first best) acc
                )
                labels
                ids
    in
    List.foldl (\_ l -> round_ l) (Dict.fromList (List.map (\i -> ( i, i )) ids)) (List.range 1 6)


computeCommunities : Entities -> Dict String Metric -> List Community
computeCommunities ents metrics =
    let
        groups =
            metrics
                |> Dict.foldl
                    (\pid m acc ->
                        if m.degree > 0 then
                            Dict.update m.community (\cur -> Just (pid :: Maybe.withDefault [] cur)) acc

                        else
                            acc
                    )
                    Dict.empty

        wOf pid =
            Dict.get pid metrics |> Maybe.map .weighted |> Maybe.withDefault 0

        orgsOf members =
            members
                |> List.filterMap (\pid -> Dict.get pid ents.people |> Maybe.andThen Data.primaryOrg)
                |> List.foldl (\o -> inc o 1) Dict.empty
                |> Dict.toList
                |> List.sortBy (Tuple.second >> negate)
                |> List.map Tuple.first
    in
    groups
        |> Dict.toList
        |> List.filter (\( _, ms ) -> List.length ms >= 3)
        |> List.sortBy (\( _, ms ) -> negate (List.length ms))
        |> List.map
            (\( cid, ms ) ->
                let
                    sorted =
                        List.sortBy (wOf >> negate) ms

                    lead =
                        sorted |> List.head |> Maybe.andThen (\p -> Dict.get p ents.people) |> Maybe.map .name |> Maybe.withDefault cid

                    orgs =
                        orgsOf ms
                in
                { id = cid
                , label = lead ++ " circle"
                , size = List.length ms
                , people = sorted
                , topOrgs = List.take 4 orgs
                , topTerms = []
                }
            )


computeCooc : List Doc -> List Cooc
computeCooc docs =
    let
        n =
            toFloat (Basics.max 1 (List.length docs))

        single =
            List.foldl (\d acc -> List.foldl (\o -> inc o 1) acc (uniq d.orgs)) Dict.empty docs

        pairs =
            List.foldl
                (\d acc ->
                    let
                        os =
                            uniq d.orgs
                    in
                    List.foldl
                        (\a acc2 ->
                            List.foldl
                                (\b acc3 ->
                                    if a < b then
                                        Dict.update ( a, b ) (\m -> Just (d.id :: Maybe.withDefault [] m)) acc3

                                    else
                                        acc3
                                )
                                acc2
                                os
                        )
                        acc
                        os
                )
                Dict.empty
                docs
    in
    pairs
        |> Dict.toList
        |> List.filter (\( _, ds ) -> List.length ds >= 2)
        |> List.map
            (\( ( a, b ), ds ) ->
                let
                    c =
                        toFloat (List.length ds)

                    ca =
                        toFloat (Dict.get a single |> Maybe.withDefault 1)

                    cb =
                        toFloat (Dict.get b single |> Maybe.withDefault 1)
                in
                Cooc a b (List.length ds) ds (c * n / (ca * cb))
            )
        |> List.sortBy (\c -> negate c.docs)


uniq : List comparable -> List comparable
uniq =
    Set.fromList >> Set.toList


{-| Months where an org or person shows up far more than usual.
-}
computeSpikes : List Doc -> Entities -> List Spike
computeSpikes docs ents =
    let
        months =
            monthsSpan "2021-01" "2024-12"

        nm =
            toFloat (List.length months)

        dated =
            List.filter (\d -> String.length d.date >= 7) docs

        series : String -> (Doc -> List String) -> Dict String (Dict String (List String))
        series _ keys =
            List.foldl
                (\d acc ->
                    List.foldl
                        (\k acc2 ->
                            Dict.update k
                                (\m ->
                                    Just
                                        (Dict.update (String.left 7 d.date)
                                            (\l -> Just (d.id :: Maybe.withDefault [] l))
                                            (Maybe.withDefault Dict.empty m)
                                        )
                                )
                                acc2
                        )
                        acc
                        (uniq (keys d))
                )
                Dict.empty
                dated

        spikesOf kind dict =
            dict
                |> Dict.toList
                |> List.concatMap
                    (\( ent, byMonth ) ->
                        let
                            counts =
                                List.map (\m -> toFloat (List.length (Dict.get m byMonth |> Maybe.withDefault []))) months

                            total =
                                List.sum counts

                            mean =
                                total / nm

                            sd =
                                sqrt (List.sum (List.map (\c -> (c - mean) ^ 2) counts) / nm)
                        in
                        if total < 8 || sd == 0 then
                            []

                        else
                            byMonth
                                |> Dict.toList
                                |> List.filterMap
                                    (\( m, ds ) ->
                                        let
                                            c =
                                                List.length ds

                                            z =
                                                (toFloat c - mean) / sd
                                        in
                                        if c >= 3 && z >= 2.5 then
                                            Just (Spike m ent kind c z ds)

                                        else
                                            Nothing
                                    )
                    )

        orgSpikes =
            spikesOf "org" (series "org" (\d -> List.filter ((/=) "usaid") d.orgs))

        personSpikes =
            spikesOf "person" (series "person" .people)
    in
    (orgSpikes ++ personSpikes)
        |> List.filter (\s -> s.kind == "org" || Dict.member s.entity ents.people)
        |> List.sortBy (\s -> negate s.z)
        |> List.take 80


computeBridges : Entities -> List Bridge
computeBridges ents =
    ents.people
        |> Dict.values
        |> List.filter (\p -> Data.primaryOrg p /= Just "usaid" && Data.primaryOrg p /= Nothing)
        |> List.filterMap
            (\p ->
                let
                    usaidN =
                        Dict.get p.id ents.neighbors
                            |> Maybe.withDefault []
                            |> List.filter (\( o, _ ) -> (Dict.get o ents.people |> Maybe.andThen Data.primaryOrg) == Just "usaid")

                    ds =
                        usaidN |> List.concatMap Tuple.second |> uniq
                in
                if List.isEmpty usaidN then
                    Nothing

                else
                    Just (Bridge p.id (Data.primaryOrg p |> Maybe.withDefault "") (List.length usaidN) ds (List.length ds))
            )
        |> List.sortBy (\b -> ( negate b.usaidContacts, negate b.nDocs ))
        |> List.take 60


computeLeads : Entities -> List Spike -> List Cooc -> List Bridge -> List Lead
computeLeads ents spikes cooc bridges =
    let
        nameOf kind id =
            if kind == "person" then
                Dict.get id ents.people |> Maybe.map .name |> Maybe.withDefault id

            else
                Dict.get id ents.orgs |> Maybe.map .name |> Maybe.withDefault id

        spikeLeads =
            spikes
                |> List.take 6
                |> List.map
                    (\s ->
                        { id = "auto-spike-" ++ s.entity ++ "-" ++ s.month
                        , title = nameOf s.kind s.entity ++ ": burst of activity in " ++ s.month
                        , detail = String.fromInt s.count ++ " documents that month (z = " ++ String.fromFloat (toFloat (round (s.z * 10)) / 10) ++ " vs. its 2021–2024 baseline). Read what happened."
                        , score = s.z
                        , kind = "spike"
                        , evidence = s.docs
                        , people =
                            if s.kind == "person" then
                                [ s.entity ]

                            else
                                []
                        , orgs =
                            if s.kind == "org" then
                                [ s.entity ]

                            else
                                []
                        }
                    )

        liftLeads =
            cooc
                |> List.filter (\c -> c.docs >= 4 && c.a /= "usaid" && c.b /= "usaid")
                |> List.sortBy (\c -> negate (c.lift * logBase 2 (toFloat c.docs + 1)))
                |> List.take 4
                |> List.map
                    (\c ->
                        { id = "auto-cooc-" ++ c.a ++ "-" ++ c.b
                        , title = nameOf "org" c.a ++ " + " ++ nameOf "org" c.b ++ " named together unusually often"
                        , detail = String.fromInt c.docs ++ " shared documents, " ++ String.fromFloat (toFloat (round (c.lift * 10)) / 10) ++ "× what chance would predict."
                        , score = c.lift
                        , kind = "co-occurrence"
                        , evidence = c.docIds
                        , people = []
                        , orgs = [ c.a, c.b ]
                        }
                    )

        bridgeLeads =
            bridges
                |> List.take 3
                |> List.map
                    (\b ->
                        { id = "auto-bridge-" ++ b.person
                        , title = nameOf "person" b.person ++ " (" ++ nameOf "org" b.org ++ ") in contact with " ++ String.fromInt b.usaidContacts ++ " USAID staff"
                        , detail = "Outside contact with the widest reach into USAID, across " ++ String.fromInt b.nDocs ++ " documents."
                        , score = toFloat b.usaidContacts
                        , kind = "bridge"
                        , evidence = b.docs
                        , people = [ b.person ]
                        , orgs = [ b.org ]
                        }
                    )
    in
    spikeLeads ++ liftLeads ++ bridgeLeads


defaultWatchlist : List String
defaultWatchlist =
    [ "disinformation"
    , "misinformation"
    , "information integrity"
    , "censorship"
    , "content moderation"
    , "fact-check"
    , "election"
    , "trusted partner"
    , "tiktok"
    , "deepfake"
    , "artificial intelligence"
    , "ukraine"
    , "covid"
    , "media literacy"
    ]


{-| Monthly document counts mentioning each term (lower-cased texts).
-}
termSeriesFromTexts : List String -> List Doc -> Dict String String -> Dict String (Dict String Float)
termSeriesFromTexts terms docs lowerTexts =
    terms
        |> List.map
            (\t ->
                let
                    q =
                        Search.parse ("\"" ++ t ++ "\"")
                in
                ( t
                , docs
                    |> List.filter (\d -> String.length d.date >= 7)
                    |> List.foldl
                        (\d acc ->
                            case Dict.get d.id lowerTexts of
                                Just txt ->
                                    if Search.matchesText q txt then
                                        Dict.update (String.left 7 d.date) (\m -> Just (1 + Maybe.withDefault 0 m)) acc

                                    else
                                        acc

                                Nothing ->
                                    acc
                        )
                        Dict.empty
                )
            )
        |> Dict.fromList


{-| Readable community names: the most central person's surname plus the
two orgs most over-represented in the group's documents and membership
(USAID is everywhere, so it rarely qualifies). "Zakem · GDI/Meta".
-}
labelCommunities : Dict String Doc -> Entities -> Analysis -> Analysis
labelCommunities docIndex ents an =
    let
        nAll =
            toFloat (Basics.max 1 (Dict.size docIndex))

        globalCount =
            docIndex
                |> Dict.values
                |> List.foldl (\d acc -> List.foldl (\o -> inc o 1) acc (uniq d.orgs)) Dict.empty

        wOf pid =
            Dict.get pid an.metrics |> Maybe.map (\m -> m.weighted + m.pagerank * 1000) |> Maybe.withDefault 0

        relabel c =
            let
                members =
                    c.people |> List.filterMap (\pid -> Dict.get pid ents.people)

                size =
                    toFloat (Basics.max 1 (List.length members))

                cDocs =
                    members |> List.concatMap .headerDocs |> uniq |> List.filterMap (\d -> Dict.get d docIndex)

                nC =
                    toFloat (Basics.max 1 (List.length cDocs))

                docCount =
                    cDocs |> List.foldl (\d acc -> List.foldl (\o -> inc o 1) acc (uniq d.orgs)) Dict.empty

                memberCount =
                    members |> List.foldl (\p acc -> List.foldl (\o -> inc o 1) acc (uniq p.orgs)) Dict.empty

                score o =
                    let
                        inC =
                            toFloat (Dict.get o docCount |> Maybe.withDefault 0)

                        glob =
                            toFloat (Basics.max 1 (Dict.get o globalCount |> Maybe.withDefault 0))

                        lift =
                            (inC / nC) / (glob / nAll)

                        docPart =
                            if inC >= 2 && lift > 1 then
                                (inC / nC) * logBase 2 lift

                            else
                                0

                        memPart =
                            2 * toFloat (Dict.get o memberCount |> Maybe.withDefault 0) / size
                    in
                    docPart + memPart

                distinct =
                    (Dict.keys docCount ++ Dict.keys memberCount)
                        |> uniq
                        |> List.filter (\o -> o /= "usaid" && (Dict.get o ents.orgs |> Maybe.map (not << linkDomain) |> Maybe.withDefault False))
                        |> List.map (\o -> ( o, score o ))
                        |> List.filter (\( _, v ) -> v > 0.05)
                        |> List.sortBy (Tuple.second >> negate)
                        |> List.take 2
                        |> List.map Tuple.first

                lead =
                    members |> List.sortBy (.id >> wOf >> negate) |> List.head

                surname =
                    lead |> Maybe.map (.name >> surnameOf) |> Maybe.withDefault ("#" ++ c.id)

                orgPart =
                    case distinct of
                        [] ->
                            lead |> Maybe.andThen Data.primaryOrg |> Maybe.andThen (\o -> Dict.get o ents.orgs) |> Maybe.map shortOrgName |> Maybe.withDefault "mixed"

                        os ->
                            os |> List.filterMap (\o -> Dict.get o ents.orgs) |> List.map shortOrgName |> String.join "/"
            in
            if List.isEmpty members then
                c

            else
                { c | label = surname ++ " · " ++ orgPart, topOrgs = uniqKeep (distinct ++ List.filter (\o -> Dict.get o ents.orgs |> Maybe.map (not << linkDomain) |> Maybe.withDefault False) c.topOrgs) }
    in
    { an | communities = List.map relabel an.communities }


surnameOf : String -> String
surnameOf name =
    let
        ws =
            String.words name |> List.filter (\w -> not (List.member (String.toLower (String.replace "." "" w)) [ "jr", "sr", "ii", "iii", "phd", "dr" ]))
    in
    ws |> List.reverse |> List.head |> Maybe.withDefault name


{-| "Global Disinformation Index" -> "GDI", "Meta / Facebook" -> "Meta",
"National Security Council (EOP)" -> "NSC".
-}
shortOrgName : Data.Org -> String
shortOrgName o =
    let
        base =
            o.name
                |> String.split " / "
                |> List.head
                |> Maybe.withDefault o.name
                |> String.split " ("
                |> List.head
                |> Maybe.withDefault o.name
                |> String.trim
                |> dropPrefixes [ "U.S. ", "US ", "Dept. of ", "Department of the ", "Department of " ]

        stop =
            [ "for", "of", "the", "and", "on", "in", "at", "&" ]

        acronym =
            base
                |> String.words
                |> List.filter (\w -> not (List.member (String.toLower w) stop))
                |> List.filterMap (String.uncons >> Maybe.map Tuple.first)
                |> List.filter Char.isUpper
                |> String.fromList
    in
    if String.length base <= 12 then
        base

    else if String.length acronym >= 2 then
        acronym

    else
        String.left 12 base


{-| Domains seen only in URLs or OCR noise ("usald.gov", "docs.google.com"):
no person has an address there, so they are not real counterparties.
-}
linkDomain : Data.Org -> Bool
linkDomain o =
    String.startsWith "dom:" o.id && List.isEmpty o.people


dropPrefixes : List String -> String -> String
dropPrefixes ps s =
    List.foldl
        (\p acc ->
            if String.startsWith p acc then
                String.dropLeft (String.length p) acc

            else
                acc
        )
        s
        ps


{-| Dedupe keeping first occurrence order.
-}
uniqKeep : List comparable -> List comparable
uniqKeep xs =
    xs
        |> List.foldl
            (\x ( seen, acc ) ->
                if Set.member x seen then
                    ( seen, acc )

                else
                    ( Set.insert x seen, x :: acc )
            )
            ( Set.empty, [] )
        |> Tuple.second
        |> List.reverse
