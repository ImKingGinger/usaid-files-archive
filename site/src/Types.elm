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



-- ROUTES (hash based, so any static file server works)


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


parseRoute : Url -> Route
parseRoute url =
    let
        frag =
            Maybe.withDefault "" url.fragment
                |> (\f ->
                        if String.startsWith "/" f then
                            String.dropLeft 1 f

                        else
                            f
                   )

        ( path, query ) =
            case String.split "?" frag of
                pth :: rest ->
                    ( pth, String.join "?" rest )

                [] ->
                    ( "", "" )

        q =
            parseQuery query
    in
    case String.split "/" path of
        [ "" ] ->
            if String.trim query == "" then
                TerminalR

            else
                DocsR (parseFilters q)

        [ "terminal" ] ->
            TerminalR

        [ "docs" ] ->
            DocsR (parseFilters q)

        [ "doc", id ] ->
            DocR (dec id)

        [ "people" ] ->
            PeopleR

        [ "person", id ] ->
            PersonR (dec id)

        [ "orgs" ] ->
            OrgsR

        [ "org", id ] ->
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

        _ ->
            NotFound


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
    "/#/docs" ++ qs [ ( "q", f.q ), ( "person", f.person ), ( "org", f.org ), ( "org2", f.org2 ), ( "from", f.from ), ( "to", f.to ), ( "type", f.docType ), ( "batch", f.batch ), ( "sort", f.sort ), ( "hdr", f.hdr ) ]


monthDocsHref : Filters -> String -> String
monthDocsHref f m =
    docsHref { f | from = m, to = m, sort = "date-asc" }


{-| Every document has a pre-rendered page (elm-pages, app/Route/Doc/Id_.elm). -}
docHref : String -> String
docHref id =
    "/doc/" ++ Url.percentEncode id ++ "/"


{-| Enriched people have a pre-rendered page at /person/<slug>/ (slugs from
data/slugs.json); everyone else opens in the explorer.
-}
personHref : Entities -> String -> String
personHref ents id =
    case Dict.get id ents.slugs.people of
        Just slug ->
            "/person/" ++ slug ++ "/"

        Nothing ->
            explorerPersonHref id


explorerPersonHref : String -> String
explorerPersonHref id =
    "/#/person/" ++ Url.percentEncode id


orgHref : Entities -> String -> String
orgHref ents id =
    case Dict.get id ents.slugs.orgs of
        Just slug ->
            "/org/" ++ slug ++ "/"

        Nothing ->
            explorerOrgHref id


explorerOrgHref : String -> String
explorerOrgHref id =
    "/#/org/" ++ Url.percentEncode id


pairHref : String -> String -> String
pairHref x y =
    "/#/network/" ++ Url.percentEncode x ++ "/" ++ Url.percentEncode y


betweenHref : String -> String -> String
betweenHref x y =
    "/#/between/" ++ Url.percentEncode x ++ "/" ++ Url.percentEncode y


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
or Shared) owns the Browser.Navigation.Key and performs these.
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
    , viewPath : String -- the page part of the URL (no ?query), for analytics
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
