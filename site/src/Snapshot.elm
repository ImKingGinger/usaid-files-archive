module Snapshot exposing
    ( Snapshot
    , forDoc
    , forOrg
    , forPerson
    , loaded
    , toModel
    )

{-| The slice of the explorer's data one pre-rendered page needs.

At build time elm-pages loads everything (see app/PageData.elm), builds the
same fully loaded `Model` the browser would (`loaded`), and cuts it down to a
`Snapshot` for each page. The snapshot is the route's data: it is serialised
into the page and turned back into a `Model` on the client (`toModel`), so the
explorer's own views render the page on the server and hydrate in the
browser. A document page carries its own text, not the 7 MB texts.json.

-}

import Analysis exposing (Analysis)
import Data exposing (Contexts, Doc, Entities, Org, Person)
import Dict exposing (Dict)
import Enriched
import Explorer
import Json.Decode as D
import Json.Encode as E
import PDocs
import Set exposing (Set)
import Types exposing (..)
import Ui


type alias Snapshot =
    { docs : List Doc
    , docOrder : List String
    , ents : Entities
    , texts : Dict String String
    , contexts : Contexts
    , eOrgs : Dict String Enriched.OrgE
    , interlocks : List Enriched.Interlock
    , ePeople : Dict String Enriched.PersonE
    , findings : List Enriched.Finding
    , an : Analysis
    , personByName : Dict String String
    }


{-| Everything loaded, exactly as the browser explorer would have it once all
the JSON has arrived (texts and contexts aside: pages get theirs separately).
-}
loaded :
    { docs : List Doc
    , ents : Entities
    , slugs : Data.Slugs
    , orgs : Enriched.OrgsFile
    , people : Dict String Enriched.PersonE
    , findings : List Enriched.Finding
    , analysis : Analysis
    }
    -> Model
loaded d =
    let
        m0 =
            Explorer.emptyModel E.null TerminalR "/"
    in
    Explorer.refresh
        { m0
            | slugs = d.slugs
            , docs = Loaded d.docs
            , docIndex = Dict.fromList (List.map (\x -> ( x.id, x )) d.docs)
            , entities = Loaded d.ents
            , texts = Loaded Dict.empty
            , contexts = Loaded Dict.empty
            , eOrgs = Have d.orgs.orgs
            , interlocks = d.orgs.interlocks
            , ePeople = Have d.people
            , findings = Have d.findings
            , analysisFile = Have d.analysis

            -- analysis.json has every section, so the browser's own fallback
            -- analysis (slow: metrics, communities) never shows through the
            -- merge; seeding it with the file skips computing it per page.
            , fallback = d.analysis
        }


{-| The client-side model for a pre-rendered page.
-}
toModel : D.Value -> Route -> String -> Snapshot -> Model
toModel notes route path s =
    let
        m0 =
            Explorer.emptyModel notes route path
    in
    { m0
        | prerendered = True
        , slugsDone = True
        , slugs = s.ents.slugs
        , docs = Loaded s.docs
        , docIndex = Dict.fromList (List.map (\x -> ( x.id, x )) s.docs)
        , docOrder = s.docOrder
        , entities = Loaded s.ents
        , texts = Loaded s.texts
        , lowerTexts = Dict.map (\_ t -> String.toLower t) s.texts
        , contexts = Loaded s.contexts
        , eOrgs = Have s.eOrgs
        , interlocks = s.interlocks
        , ePeople = Have s.ePeople
        , findings = Have s.findings
        , analysisFile = Have s.an
        , fallback = s.an
        , an = s.an
        , personByName = s.personByName
    }



-- PICKING


pick : List comparable -> Dict comparable v -> Dict comparable v
pick keys dict =
    List.foldl
        (\k acc ->
            case Dict.get k dict of
                Just v ->
                    Dict.insert k v acc

                Nothing ->
                    acc
        )
        Dict.empty
        keys


docsOf : Model -> List String -> List Doc
docsOf model ids =
    Set.fromList ids |> Set.toList |> List.filterMap (\i -> Dict.get i model.docIndex)


withLoaded : Model -> (List Doc -> Entities -> Maybe a) -> Maybe a
withLoaded model f =
    case ( model.docs, model.entities ) of
        ( Loaded docs, Loaded ents ) ->
            f docs ents

        _ ->
            Nothing


findingsOf : Model -> List Enriched.Finding
findingsOf model =
    optToMaybe model.findings |> Maybe.withDefault []


{-| People on the documents' headers and in their text, plus their orgs.
-}
peopleOfDocs : List Doc -> List String
peopleOfDocs docs =
    List.concatMap (\d -> d.people ++ d.from ++ d.to) docs


orgsOfPeople : Entities -> List String -> List String
orgsOfPeople ents pids =
    List.concatMap (\pid -> Dict.get pid ents.people |> Maybe.map .orgs |> Maybe.withDefault []) pids


{-| The people and orgs a page mentions. Only the page's own subjects
(`fullPeople`, `fullOrgs`) keep their document lists; for everyone else a
page shows a name, org, title and link, so those lists are left out.
-}
slimEnts : Entities -> { people : List String, orgs : List String, fullPeople : List String, fullOrgs : List String } -> Entities
slimEnts ents k =
    let
        fullP =
            Set.fromList k.fullPeople

        fullO =
            Set.fromList k.fullOrgs

        slimPerson pid p =
            if Set.member pid fullP then
                p

            else
                { p | headerDocs = [], mentionDocs = [], sent = [], received = [], roles = Ui.shownRoles p }

        slimOrg oid o =
            if Set.member oid fullO then
                o

            else
                { o | docs = [], people = [], descriptions = [] }
    in
    { slugs = ents.slugs
    , people = pick k.people ents.people |> Dict.map slimPerson
    , orgs = pick k.orgs ents.orgs |> Dict.map slimOrg
    , edges = []
    , neighbors = Dict.empty
    , orgPairs = Dict.empty
    }


empty : Model -> Entities -> Snapshot
empty model ents =
    { docs = []
    , docOrder = model.docOrder
    , ents = ents
    , texts = Dict.empty
    , contexts = Dict.empty
    , eOrgs = Dict.empty
    , interlocks = []
    , ePeople = Dict.empty
    , findings = []
    , an = Analysis.empty
    , personByName = Dict.empty
    }



-- PAGES


{-| A document: itself, its related documents and its neighbours in date
order, the people and orgs it names, and the findings that cite it. The text
is added by the route.
-}
forDoc : Model -> String -> Maybe Snapshot
forDoc model id =
    withLoaded model <|
        \_ ents ->
            Dict.get id model.docIndex
                |> Maybe.map
                    (\d ->
                        let
                            ( prev, next ) =
                                PDocs.neighbors model id

                            docs =
                                d
                                    :: List.map Tuple.first (PDocs.relatedDocs model.docIndex d)
                                    ++ docsOf model (List.filterMap identity [ prev, next ])

                            pids =
                                d.people ++ d.from ++ d.to

                            base =
                                empty model (slimEnts ents { people = pids, orgs = d.orgs ++ orgsOfPeople ents pids, fullPeople = [], fullOrgs = [] })
                        in
                        { base
                            | docs = docs
                            , findings = PDocs.citingFindings (findingsOf model) d
                        }
                    )


{-| Analysis cut to what a person or org page shows (the callers then keep
only the metrics they show, with a person's ranks precomputed).
-}
slimAnalysis : Analysis -> (Analysis.Community -> Bool) -> (Analysis.Spike -> Bool) -> (Analysis.Lead -> Bool) -> (Analysis.Broker -> Bool) -> (Analysis.Cooc -> Bool) -> Analysis
slimAnalysis an keepComm keepSpike keepLead keepBroker keepCooc =
    { an
        | communities = List.filter keepComm an.communities
        , monthly = []
        , termsOverall = []
        , termsByQuarter = Dict.empty
        , termSeries = Dict.empty
        , cooc = List.filter keepCooc an.cooc
        , pairsMonthly = Dict.empty
        , spikes = List.filter keepSpike an.spikes
        , money = []
        , brokers = List.filter keepBroker an.brokers
        , bridges = []
        , leads = List.filter keepLead an.leads
    }


{-| A person (the extracted one an enriched profile was matched to). The
contexts ("p:<id>" snippets) are added by the route.
-}
forPerson : Model -> String -> Maybe Snapshot
forPerson model pid =
    withLoaded model <|
        \_ ents ->
            Dict.get pid ents.people
                |> Maybe.map
                    (\person ->
                        let
                            nbrs =
                                Dict.get pid ents.neighbors |> Maybe.withDefault []

                            roleDocs =
                                List.map .doc person.roles

                            myDocs =
                                docsOf model (Data.allDocs person ++ roleDocs)

                            comm =
                                Ui.metricOf model pid |> Maybe.andThen (\mm -> Ui.communityOf model mm.community)

                            bridge =
                                model.an.brokers |> List.filter (\b -> b.person == pid || Ui.matchesName b.person person.name)

                            pids =
                                pid
                                    :: List.map Tuple.first nbrs
                                    ++ (comm |> Maybe.map .people |> Maybe.withDefault [])
                                    ++ peopleOfDocs myDocs

                            oids =
                                orgsOfPeople ents pids
                                    ++ List.concatMap .orgs myDocs
                                    ++ List.concatMap .orgsBridged bridge

                            slim =
                                slimEnts ents { people = pids, orgs = oids, fullPeople = [ pid ], fullOrgs = [] }

                            base =
                                empty model { slim | neighbors = pick [ pid ] ents.neighbors }

                            mentions x =
                                x == pid || Ui.matchesName x person.name
                        in
                        { base
                            | docs = myDocs
                            , ePeople = pick [ person.name ] (optToMaybe model.ePeople |> Maybe.withDefault Dict.empty)
                            , findings = Ui.findingsForPerson model person
                            , an =
                                slimAnalysis model.an
                                    (\c -> Just c == comm)
                                    (\s -> s.kind == "person" && mentions s.entity)
                                    (\l -> List.any mentions l.people)
                                    (\b -> mentions b.person)
                                    (\_ -> False)
                                    |> (\an ->
                                            { an
                                                | metrics = pick [ pid ] an.metrics
                                                , ranks =
                                                    Ui.rankKeys
                                                        |> List.filterMap (\k -> Ui.rankAmong model.an.metrics k pid |> Maybe.map (\r -> ( k, Dict.singleton pid r )))
                                                        |> Dict.fromList
                                            }
                                       )
                        }
                    )


{-| An organization: its documents, members and their contacts, cross-org
links, and its enriched profile. Every org stays (funders and parents are
looked up by name). Contexts ("o:<id>") are added by the route.
-}
forOrg : Model -> String -> Maybe Snapshot
forOrg model oid =
    withLoaded model <|
        \_ ents ->
            Dict.get oid ents.orgs
                |> Maybe.map
                    (\o ->
                        let
                            myDocs =
                                docsOf model (o.docs ++ List.map .doc o.descriptions)

                            nbrs =
                                pick o.people ents.neighbors

                            crossEdges =
                                ents.orgPairs |> Dict.filter (\( x, y ) _ -> x == oid || y == oid)

                            pids =
                                o.people
                                    ++ List.concatMap (List.map Tuple.first) (Dict.values nbrs)
                                    ++ List.concatMap (List.concatMap (\e -> [ e.a, e.b ])) (Dict.values crossEdges)
                                    ++ peopleOfDocs myDocs

                            eOrg =
                                optToMaybe model.eOrgs |> Maybe.andThen (Dict.get oid)

                            leaderNames =
                                eOrg |> Maybe.map (.leaders >> List.map (.name >> String.trim >> String.toLower)) |> Maybe.withDefault []

                            slim =
                                slimEnts ents { people = pids, orgs = Dict.keys ents.orgs, fullPeople = o.people, fullOrgs = [ oid ] }

                            base =
                                empty model { slim | neighbors = nbrs, orgPairs = crossEdges }
                        in
                        { base
                            | docs = myDocs
                            , eOrgs = eOrg |> Maybe.map (Dict.singleton oid) |> Maybe.withDefault Dict.empty
                            , interlocks = model.interlocks
                            , findings = Ui.findingsForOrg model o
                            , personByName = pick leaderNames model.personByName
                            , an =
                                slimAnalysis model.an
                                    (\_ -> False)
                                    (\s -> s.kind == "org" && s.entity == oid)
                                    (\l -> List.member oid l.orgs)
                                    (\_ -> False)
                                    (\c -> c.a == oid || c.b == oid)
                                    |> (\an -> { an | metrics = pick o.people an.metrics })
                        }
                    )
