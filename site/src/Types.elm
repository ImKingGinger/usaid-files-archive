module Types exposing (..)

{-| Routes, model and messages shared by every page module.
-}

import Analysis exposing (Analysis)
import Data exposing (Contexts, Doc, Entities)
import Dict exposing (Dict)
import Enriched
import File exposing (File)
import Graph
import Http
import Json.Decode as D
import Notes exposing (Funder, Note)
import Set exposing (Set)
import Url exposing (Url)



-- ROUTES


type alias Filters =
    { q : String
    , person : String
    , org : String
    , org2 : String
    , from : String
    , to : String
    , docType : String
    , batch : String
    , sort : String
    , hdr : String
    }


emptyFilters : Filters
emptyFilters =
    Filters "" "" "" "" "" "" "" "" "" ""


{-| Free-form query params for the newer pages.
-}
type alias Q =
    Dict String String


type Route
    = TerminalR
    | DocsR Filters
    | DocR String
    | PeopleR
    | PersonR String
    | OrgsR
    | OrgR String
    | NetworkR
    | PairR String String
    | BetweenR String String
    | MoneyR
    | GraphR Q
    | MatrixR Q
    | TimelineR Q
    | FlowR Q
    | FindingsR Q
    | LeadsR Q
    | ContributeR
    | NotFound


dec : String -> String
dec s =
    Url.percentDecode (String.replace "+" " " s) |> Maybe.withDefault s


parseQuery : String -> Q
parseQuery query =
    String.split "&" query
        |> List.filterMap
            (\kv ->
                case String.split "=" kv of
                    [ k, v ] ->
                        Just ( k, dec v )

                    _ ->
                        Nothing
            )
        |> Dict.fromList


{-| The explorer page a URL shows. Every page has a real path (/graph/,
/network/meta/usaid/, /docs/?q=…); options and filters are in the query
string. Old hash links (/#/graph?org=meta) parse to the same routes, and the
explorer then moves them to their path (see `legacyQuery`).
-}
parseRoute : Url -> Route
parseRoute url =
    case legacyFragment url of
        Just frag ->
            parseHash frag

        Nothing ->
            parseSegments (pathSegments url.path) (Maybe.withDefault "" url.query)


{-| "graph?org=meta" from an old ".../#/graph?org=meta" link.
-}
legacyFragment : Url -> Maybe String
legacyFragment url =
    case url.fragment of
        Just f ->
            if String.startsWith "/" f then
                Just (String.dropLeft 1 f)

            else
                Nothing

        Nothing ->
            Nothing


{-| The query string of an old hash link ("org=meta" from "#/graph?org=meta"),
or Nothing for a path URL.
-}
legacyQuery : Url -> Maybe String
legacyQuery url =
    legacyFragment url |> Maybe.map (splitQuery >> Tuple.second)


splitQuery : String -> ( String, String )
splitQuery s =
    case String.split "?" s of
        pth :: rest ->
            ( pth, String.join "?" rest )

        [] ->
            ( "", "" )


pathSegments : String -> List String
pathSegments path =
    String.split "/" path |> List.filter ((/=) "")


{-| The hash routes: #/person/<id> and #/org/<id> took ids (those paths are
now pages named by slug), and "#/?q=" was a search.
-}
parseHash : String -> Route
parseHash frag =
    let
        ( path, query ) =
            splitQuery frag
    in
    case String.split "/" path of
        [ "" ] ->
            if String.trim query == "" then
                TerminalR

            else
                DocsR (parseFilters (parseQuery query))

        [ "person", id ] ->
            PersonR (dec id)

        [ "org", id ] ->
            OrgR (dec id)

        segs ->
            parseSegments (List.filter ((/=) "") segs) query


parseSegments : List String -> String -> Route
parseSegments segs query =
    let
        q =
            parseQuery query
    in
    case segs of
        [] ->
            TerminalR

        [ "terminal" ] ->
            TerminalR

        [ "docs" ] ->
            DocsR (parseFilters q)

        [ "doc", id ] ->
            DocR (dec id)

        [ "people" ] ->
            PeopleR

        [ "people", id ] ->
            PersonR (dec id)

        [ "orgs" ] ->
            OrgsR

        [ "orgs", id ] ->
            OrgR (dec id)

        [ "network" ] ->
            NetworkR

        [ "network", x, y ] ->
            PairR (dec x) (dec y)

        [ "between", x, y ] ->
            BetweenR (dec x) (dec y)

        [ "money" ] ->
            MoneyR

        [ "graph" ] ->
            GraphR q

        [ "matrix" ] ->
            MatrixR q

        [ "timeline" ] ->
            TimelineR q

        [ "flow" ] ->
            FlowR q

        [ "findings" ] ->
            FindingsR q

        [ "leads" ] ->
            LeadsR q

        [ "analysis" ] ->
            LeadsR q

        [ "contribute" ] ->
            ContributeR

        _ ->
            NotFound


{-| The pages the explorer kept in Shared shows: everything but the document,
person and organization pages, which run their own copy over a snapshot.
-}
isExplorerPath : List String -> Bool
isExplorerPath segs =
    case segs of
        "doc" :: _ ->
            False

        "person" :: _ ->
            False

        "org" :: _ ->
            False

        _ ->
            True


{-| The canonical path of a route. People and orgs with a pre-rendered page
live at /person/<slug>/ and /org/<slug>/ instead (`personPath`, `orgPath`).
NotFound has none.
-}
routePath : Route -> Maybe String
routePath r =
    case r of
        TerminalR ->
            Just "/"

        DocsR _ ->
            Just "/docs/"

        DocR id ->
            Just (docHref id)

        PeopleR ->
            Just "/people/"

        PersonR id ->
            Just (explorerPersonHref id)

        OrgsR ->
            Just "/orgs/"

        OrgR id ->
            Just (explorerOrgHref id)

        NetworkR ->
            Just "/network/"

        PairR x y ->
            Just (pairPath Data.emptySlugs x y)

        BetweenR x y ->
            Just (betweenHref x y)

        MoneyR ->
            Just "/money/"

        GraphR _ ->
            Just "/graph/"

        MatrixR _ ->
            Just "/matrix/"

        TimelineR _ ->
            Just "/timeline/"

        FlowR _ ->
            Just "/flow/"

        FindingsR _ ->
            Just "/findings/"

        LeadsR _ ->
            Just "/leads/"

        ContributeR ->
            Just "/contribute/"

        NotFound ->
            Nothing


parseFilters : Q -> Filters
parseFilters pairs =
    let
        get k =
            Dict.get k pairs |> Maybe.withDefault ""
    in
    { q = get "q"
    , person = get "person"
    , org = get "org"
    , org2 = get "org2"
    , from = get "from"
    , to = get "to"
    , docType = get "type"
    , batch = get "batch"
    , sort = normSort (get "sort")
    , hdr = get "hdr"
    }


{-| URL aliases (webmcp/llms.txt use oldest/newest). Undated documents sort
last in both directions; see Ui.sortDocs.
-}
normSort : String -> String
normSort s =
    case String.toLower s of
        "newest" ->
            ""

        "date-desc" ->
            ""

        "oldest" ->
            "date-asc"

        "asc" ->
            "date-asc"

        other ->
            other


qs : List ( String, String ) -> String
qs parts =
    case List.filter (\( _, v ) -> v /= "") parts of
        [] ->
            ""

        ps ->
            "?" ++ String.join "&" (List.map (\( k, v ) -> k ++ "=" ++ Url.percentEncode v) ps)


withQ : String -> Q -> String
withQ path q =
    path ++ qs (Dict.toList q)


docsHref : Filters -> String
docsHref f =
    "/docs/" ++ qs [ ( "q", f.q ), ( "person", f.person ), ( "org", f.org ), ( "org2", f.org2 ), ( "from", f.from ), ( "to", f.to ), ( "type", f.docType ), ( "batch", f.batch ), ( "sort", f.sort ), ( "hdr", f.hdr ) ]


monthDocsHref : Filters -> String -> String
monthDocsHref f m =
    docsHref { f | from = m, to = m, sort = "date-asc" }


{-| One path segment. Ids are plain ("p12", "meta", "batch-2-001") apart from
a few org ids like "dom:ogilvy.com"; ":" is allowed in a path, so it stays
as is (the pre-rendered directories are named that way).
-}
seg : String -> String
seg id =
    Url.percentEncode id |> String.replace "%3A" ":"


{-| Every document has a pre-rendered page (elm-pages, app/Route/Doc/Id_.elm). -}
docHref : String -> String
docHref id =
    "/doc/" ++ seg id ++ "/"


{-| Enriched people have a pre-rendered page at /person/<slug>/ (slugs from
data/slugs.json); everyone else is at /people/<id>/.
-}
personHref : Entities -> String -> String
personHref ents id =
    personPath ents.slugs id


personPath : Data.Slugs -> String -> String
personPath slugs id =
    case Dict.get id slugs.people of
        Just slug ->
            "/person/" ++ slug ++ "/"

        Nothing ->
            explorerPersonHref id


explorerPersonHref : String -> String
explorerPersonHref id =
    "/people/" ++ seg id ++ "/"


orgHref : Entities -> String -> String
orgHref ents id =
    orgPath ents.slugs id


orgPath : Data.Slugs -> String -> String
orgPath slugs id =
    case Dict.get id slugs.orgs of
        Just slug ->
            "/org/" ++ slug ++ "/"

        Nothing ->
            explorerOrgHref id


explorerOrgHref : String -> String
explorerOrgHref id =
    "/orgs/" ++ seg id ++ "/"


{-| Pairs are unordered: the URL names the two orgs by slug (path-safe, the
id itself for most orgs; "dom:ogilvy.com" is "dom-ogilvy-com") in sorted
order, the order their pages are pre-rendered in (scripts/page_index.py).
-}
pairHref : Entities -> String -> String -> String
pairHref ents x y =
    pairPath ents.slugs x y


pairPath : Data.Slugs -> String -> String -> String
pairPath slugs x y =
    let
        a =
            orgSlug slugs x

        b =
            orgSlug slugs y
    in
    "/network/" ++ seg (Basics.min a b) ++ "/" ++ seg (Basics.max a b) ++ "/"


{-| The org's slug, for URLs; the id when it has none.
-}
orgSlug : Data.Slugs -> String -> String
orgSlug slugs id =
    Dict.get id slugs.orgs |> Maybe.withDefault id


{-| The org a URL segment names: its id, or its slug.
-}
orgIdOf : Data.Slugs -> String -> String
orgIdOf slugs s =
    if Dict.member s slugs.orgs then
        s

    else
        Dict.foldl
            (\id slug found ->
                if slug == s then
                    id

                else
                    found
            )
            s
            slugs.orgs


{-| A route with the orgs it names (by slug or id in the URL) as ids.
-}
resolveOrgs : Data.Slugs -> Route -> Route
resolveOrgs slugs r =
    case r of
        OrgR id ->
            OrgR (orgIdOf slugs id)

        PairR x y ->
            PairR (orgIdOf slugs x) (orgIdOf slugs y)

        _ ->
            r


betweenHref : String -> String -> String
betweenHref x y =
    "/between/" ++ seg (Basics.min x y) ++ "/" ++ seg (Basics.max x y) ++ "/"


routeKind : Route -> String
routeKind r =
    case r of
        TerminalR ->
            "terminal"

        DocsR _ ->
            "docs"

        DocR id ->
            "doc:" ++ id

        PeopleR ->
            "people"

        PersonR id ->
            "person:" ++ id

        OrgsR ->
            "orgs"

        OrgR id ->
            "org:" ++ id

        NetworkR ->
            "network"

        PairR x y ->
            "pair:" ++ x ++ "/" ++ y

        BetweenR x y ->
            "between:" ++ x ++ "/" ++ y

        MoneyR ->
            "money"

        GraphR _ ->
            "graph"

        MatrixR _ ->
            "matrix"

        TimelineR _ ->
            "timeline"

        FlowR _ ->
            "flow"

        FindingsR _ ->
            "findings"

        LeadsR _ ->
            "leads"

        ContributeR ->
            "contribute"

        NotFound ->
            "404"



-- MODEL


type Status a
    = Loading
    | Failed String
    | Loaded a


{-| Optional data files that other tools may still be writing.
-}
type Opt a
    = Pending
    | Absent String
    | Have a


optToMaybe : Opt a -> Maybe a
optToMaybe o =
    case o of
        Have a ->
            Just a

        _ ->
            Nothing


{-| A navigation the explorer asks its host for. The host (an elm-pages route
or Shared) owns the Browser.Navigation.Key and performs these. A Replace
that only changes the query string is done without elm-pages (Shared), so
typing in a search box doesn't fetch the page's data again.
-}
type NavReq
    = Push String
    | Replace String
    | Back
    | Load String


type alias Model =
    { navOut : List NavReq
    , prerendered : Bool -- a pre-rendered page's slice of the data, not the whole archive
    , reporting : Bool -- send GA page views (off while another elm-pages route is showing)
    , slugs : Data.Slugs
    , route : Route
    , here : String -- the URL's path and ?query (the explorer on Shared only)
    , legacy : Maybe String -- an old #/… link's query, until it is moved to its path
    , slugsDone : Bool -- slugs.json answered, so person/org links are final
    , viewPath : String -- the page part of the URL (no ?query), for analytics; "" while redirecting
    , sentPath : String -- the last viewPath reported as a page view
    , docs : Status (List Doc)
    , docIndex : Dict String Doc
    , docOrder : List String
    , entities : Status Entities
    , texts : Status (Dict String String)
    , lowerTexts : Dict String String
    , contexts : Status Contexts
    , eOrgs : Opt (Dict String Enriched.OrgE)
    , interlocks : List Enriched.Interlock
    , ePeople : Opt (Dict String Enriched.PersonE)
    , findings : Opt (List Enriched.Finding)
    , analysisFile : Opt Analysis
    , fallback : Analysis
    , an : Analysis
    , personByName : Dict String String
    , notes : Dict String Note
    , docQuery : String
    , peopleQuery : String
    , peopleOrg : String
    , orgQuery : String
    , highlight : String
    , tlFilter : String
    , showAll : Set String
    , draft : Funder
    , flash : String

    -- command bar + keyboard
    , cmdText : String
    , cmdSlash : Bool
    , cmdOpen : Bool
    , cmdSel : Int
    , cursor : Int
    , gPending : Bool
    , help : Bool
    , actMode : String

    -- graph
    , layout : Graph.Layout
    , layoutCache : Dict String Graph.Layout
    , hoverNode : String
    , selNode : String
    , pointer : String
    , mobile : Bool
    }



-- MESSAGES


type alias KeyEvent =
    { key : String, typing : Bool, mod : Bool }


type Msg
    = NoOp
    | UrlChanged Url
    | GotDocs (Result Http.Error (List Doc))
    | GotEntities (Result Http.Error Entities)
    | GotTexts (Result Http.Error (Dict String String))
    | GotContexts (Result Http.Error Contexts)
    | GotEOrgs (Result Http.Error Enriched.OrgsFile)
    | GotEPeople (Result Http.Error (Dict String Enriched.PersonE))
    | GotFindings (Result Http.Error (List Enriched.Finding))
    | GotAnalysis (Result Http.Error Analysis)
    | GotSlugs (Result Http.Error Data.Slugs)
    | Reload
    | SetDocQuery String
    | SetFilters Filters
    | SetPeopleQuery String
    | SetPeopleOrg String
    | SetOrgQuery String
    | SetHighlight String
    | SetTlFilter String
    | ShowAll String
    | OpenDoc String
    | GoTo String
    | ReplaceUrl String
    | SetNoteText String String
    | DraftName String
    | DraftKind String
    | DraftAmount String
    | DraftSource String
    | AddFunder String
    | RemoveFunder String Int
    | ExportNotes
    | ImportNotes
    | NotesFileSelected File
    | NotesFileLoaded String
    | NotesReplaced D.Value
      -- terminal
    | CmdInput String
    | CmdKey String
    | CmdFocus Bool
    | CmdPick String
    | KeyDown KeyEvent
    | ToggleHelp
    | SetActMode String
    | SetCursor Int
    | Tick
    | HoverNode String
    | NodeClick String
    | SelectNode String
    | SetPointer String
    | Resized Int
