module Explorer exposing
    ( Model
    , Msg
    , documentTitle
    , emptyModel
    , init
    , initPage
    , onUrl
    , ready
    , reenter
    , refresh
    , relHref
    , subscriptions
    , takeNav
    , trackPageView
    , update
    , view
    )

{-| The interactive explorer: pages over the JSON in /data/, each at its own
path (/graph/?org=meta, /network/meta/usaid/, /docs/?q=…).

It used to be the whole app (Browser.application). Now elm-pages hosts it:
Shared keeps one fully loaded explorer for the explorer's pages (/, /docs/ and
app/Route/SPLAT\_\_.elm), so its state survives moving between them and a trip
to a document page and back; each other pre-rendered route (/doc/<id>/,
/person/<slug>/, /org/<slug>/) runs its own copy over just the data that page
needs (see Snapshot.elm). The host owns the navigation key, so navigation goes
out through `takeNav`, and the host reports every URL change (`onUrl`).

-}

import Analysis
import Browser
import Browser.Dom
import Browser.Events
import CmdBar
import Data exposing (Doc, Entities)
import Dict exposing (Dict)
import Enriched
import File
import File.Download
import File.Select
import Graph
import Html exposing (..)
import Html.Attributes exposing (..)
import Html.Events exposing (..)
import Http
import Json.Decode as D
import Json.Encode as E
import Notes
import PContribute
import PDocs
import PFind
import POrg
import PPerson
import PViz
import Ports
import Set
import Task
import Terminal
import Types exposing (..)
import Ui
import Url exposing (Url)


type alias Model =
    Types.Model


type alias Msg =
    Types.Msg


{-| Nothing loaded yet; `path` is the page part of the URL, for analytics.
-}
emptyModel : D.Value -> Route -> String -> Model
emptyModel flags route path =
    { navOut = []
    , prerendered = False
    , reporting = True
    , slugs = Data.emptySlugs
    , route = route
    , here = ""
    , legacy = Nothing
    , slugsDone = False
    , viewPath = path
    , sentPath = ""
    , docs = Loading
    , docIndex = Dict.empty
    , docOrder = []
    , entities = Loading
    , texts = Loading
    , lowerTexts = Dict.empty
    , contexts = Loading
    , eOrgs = Pending
    , interlocks = []
    , ePeople = Pending
    , findings = Pending
    , analysisFile = Pending
    , fallback = Analysis.empty
    , an = Analysis.empty
    , personByName = Dict.empty
    , notes = D.decodeValue Notes.decoder flags |> Result.withDefault Dict.empty
    , docQuery =
        case route of
            DocsR f ->
                f.q

            _ ->
                ""
    , peopleQuery = ""
    , peopleOrg = ""
    , orgQuery = ""
    , highlight = ""
    , tlFilter = "all"
    , showAll = Set.empty
    , draft = Notes.emptyFunder
    , flash = ""
    , cmdText = ""
    , cmdSlash = False
    , cmdOpen = False
    , cmdSel = 0
    , cursor = -1
    , gPending = False
    , help = False
    , actMode = "org"
    , layout = Graph.emptyLayout
    , layoutCache = Dict.empty
    , hoverNode = ""
    , selNode = ""
    , pointer = ""
    , mobile = False
    }


{-| The explorer kept in Shared: start fetching everything.
-}
init : D.Value -> Url -> ( Model, Cmd Msg )
init flags url =
    let
        route =
            parseRoute url
    in
    ( emptyModel flags route "" |> atUrl url |> redirect
    , Cmd.batch
        [ Task.perform (\vp -> Resized (round vp.viewport.width)) Browser.Dom.getViewport
        , revealActiveTab route
        , Http.get { url = "/data/docs.json", expect = Http.expectJson GotDocs Data.docsDecoder }
        , Http.get { url = "/data/entities.json", expect = Http.expectJson GotEntities Data.entitiesDecoder }
        , Http.get { url = "/data/contexts.json", expect = Http.expectJson GotContexts Data.contextsDecoder }
        , Http.get { url = "/data/texts.json", expect = Http.expectJson GotTexts Data.textsDecoder }
        , Http.get { url = "/data/slugs.json", expect = Http.expectJson GotSlugs Data.slugsDecoder }
        , fetchEnriched
        ]
    )


{-| A pre-rendered page (its model built by Snapshot.toModel): the page view
is reported right away, since the title is already known.
-}
initPage : Model -> ( Model, Cmd Msg )
initPage model =
    trackPageView
        ( model
        , Cmd.batch
            [ Task.perform (\vp -> Resized (round vp.viewport.width)) Browser.Dom.getViewport
            , revealActiveTab model.route
            ]
        )


{-| Back on an explorer page after visiting another page: same data, new
page view.
-}
reenter : Url -> Model -> ( Model, Cmd Msg )
reenter url model =
    let
        ( m2, cmd ) =
            update (UrlChanged url) { model | sentPath = "", reporting = True }
    in
    ( m2, Cmd.batch [ cmd, revealActiveTab m2.route ] )


{-| Navigation requests made since the last call; the host performs them.
-}
takeNav : Model -> ( Model, List NavReq )
takeNav model =
    ( { model | navOut = [] }, model.navOut )


go : NavReq -> Model -> Model
go req model =
    { model | navOut = model.navOut ++ [ req ] }


{-| "/graph/?org=meta": the path and query of a URL.
-}
relHref : Url -> String
relHref url =
    url.path
        ++ (case url.query of
                Just q ->
                    if q == "" then
                        ""

                    else
                        "?" ++ q

                Nothing ->
                    ""
           )


{-| Take the route, path and query from a URL. An old #/… link is not a page
view yet: it is reported once `redirect` has moved it to its path.
-}
atUrl : Url -> Model -> Model
atUrl url model =
    let
        legacy =
            legacyQuery url
    in
    { model
        | route = parseRoute url
        , here = relHref url
        , legacy = legacy
        , viewPath =
            if legacy == Nothing then
                pagePath url

            else
                ""
    }


{-| Put the route at its canonical URL with replaceUrl, keeping the query:
an old hash link (/#/network/meta/usaid → /network/meta/usaid/, waiting for
slugs.json for #/person/<id> and #/org/<id>, which may have a page of their
own), a path without its trailing slash, a pair in the other order,
/terminal/ (→ /), and /people/<id>/ for someone with a page at
/person/<slug>/. Unknown URLs stay where they are and show "Not found".
-}
redirect : Model -> Model
redirect model0 =
    let
        -- the URL may name orgs by slug (or by an old id): the page uses ids
        model =
            if model0.slugsDone then
                { model0 | route = resolveOrgs model0.slugs model0.route }

            else
                model0

        query =
            case model.legacy of
                Just q ->
                    q

                Nothing ->
                    Tuple.second (splitQuery model.here)

        entity pathFor id =
            if model.slugsDone then
                Just (pathFor model.slugs id)

            else if model.legacy /= Nothing then
                Nothing

            else
                routePath model.route

        target =
            case model.route of
                PersonR id ->
                    entity personPath id

                OrgR id ->
                    entity orgPath id

                PairR x y ->
                    -- the URL names orgs by slug: wait for slugs.json
                    if model.slugsDone then
                        Just (pairPath model.slugs x y)

                    else
                        Nothing

                r ->
                    routePath r
    in
    case target of
        Just path ->
            let
                href =
                    if query == "" then
                        path

                    else
                        path ++ "?" ++ query
            in
            if href /= model.here || model.legacy /= Nothing then
                go (Replace href) { model | here = href, legacy = Nothing, viewPath = "" }

            else
                model

        Nothing ->
            model


{-| The host saw the URL change.
-}
onUrl : Url -> Model -> ( Model, Cmd Msg )
onUrl url model =
    update (UrlChanged url) model


{-| The data every page needs has arrived (or failed), so the explorer's own
view can replace a pre-rendered placeholder.
-}
ready : Model -> Bool
ready model =
    settled model.docs && settled model.entities && model.slugsDone


settled : Status a -> Bool
settled s =
    case s of
        Loading ->
            False

        _ ->
            True


fetchEnriched : Cmd Msg
fetchEnriched =
    Cmd.batch
        [ Http.get { url = "/data/enriched/orgs.json", expect = Http.expectJson GotEOrgs Enriched.orgsDecoder }
        , Http.get { url = "/data/enriched/people.json", expect = Http.expectJson GotEPeople Enriched.peopleDecoder }
        , Http.get { url = "/data/enriched/findings.json", expect = Http.expectJson GotFindings Enriched.findingsDecoder }
        , Http.get { url = "/data/analysis.json", expect = Http.expectJson GotAnalysis Analysis.decoder }
        ]


subscriptions : Model -> Sub Msg
subscriptions model =
    Sub.batch
        [ Ports.notesChanged NotesReplaced
        , Browser.Events.onKeyDown keyDecoder
        , Browser.Events.onResize (\w _ -> Resized w)
        , case model.route of
            GraphR _ ->
                if Graph.done model.layout && model.layout.key /= "" then
                    -- settled; URL changes re-sync it in update
                    Sub.none

                else
                    Browser.Events.onAnimationFrame (\_ -> Tick)

            _ ->
                Sub.none
        ]


keyDecoder : D.Decoder Msg
keyDecoder =
    D.map3 KeyEvent
        (D.field "key" D.string)
        (D.oneOf
            [ D.at [ "target", "tagName" ] D.string |> D.map (\t -> List.member (String.toUpper t) [ "INPUT", "TEXTAREA", "SELECT" ])
            , D.succeed False
            ]
        )
        (D.map3 (\a b c -> a || b || c)
            (D.oneOf [ D.field "ctrlKey" D.bool, D.succeed False ])
            (D.oneOf [ D.field "metaKey" D.bool, D.succeed False ])
            (D.oneOf [ D.field "altKey" D.bool, D.succeed False ])
        )
        |> D.map KeyDown



-- UPDATE


httpError : Http.Error -> String
httpError e =
    case e of
        Http.BadUrl u ->
            "bad url " ++ u

        Http.Timeout ->
            "timeout"

        Http.NetworkError ->
            "network error (are you serving site/public over HTTP?)"

        Http.BadStatus st ->
            "HTTP " ++ String.fromInt st

        Http.BadBody body ->
            "could not decode: " ++ String.left 300 body


optError : Http.Error -> String
optError e =
    case e of
        Http.BadStatus 404 ->
            "404"

        Http.BadBody _ ->
            "incomplete or invalid JSON"

        other ->
            httpError other


withNotes : Dict String Notes.Note -> Model -> ( Model, Cmd Msg )
withNotes notes model =
    ( { model | notes = notes }, Ports.saveNotes (Notes.encode notes) )


currentFilters : Model -> Filters
currentFilters model =
    case model.route of
        DocsR f ->
            f

        _ ->
            emptyFilters


{-| Recompute the browser-side analysis when its inputs arrive, then merge
with analysis.json.
-}
refresh : Model -> Model
refresh model =
    case ( model.docs, model.entities ) of
        ( Loaded docs, Loaded ents0 ) ->
            let
                ents =
                    { ents0 | slugs = model.slugs }

                fb0 =
                    if List.isEmpty model.fallback.monthly then
                        Analysis.fallback docs ents

                    else
                        model.fallback

                fileAn =
                    optToMaybe model.analysisFile

                watch =
                    case fileAn of
                        Just a ->
                            if List.isEmpty a.watchlist then
                                Analysis.defaultWatchlist

                            else
                                a.watchlist

                        Nothing ->
                            Analysis.defaultWatchlist

                fileHasSeries =
                    fileAn |> Maybe.map (.termSeries >> Dict.isEmpty >> not) |> Maybe.withDefault False

                fb =
                    if not fileHasSeries && not (Dict.isEmpty model.lowerTexts) && (Dict.isEmpty fb0.termSeries || fb0.watchlist /= watch) then
                        { fb0 | termSeries = Analysis.termSeriesFromTexts watch docs model.lowerTexts, watchlist = watch }

                    else
                        fb0
            in
            { model
                | entities = Loaded ents
                , fallback = fb
                , an =
                    -- communities come from analysis.json when it exists; until it has
                    -- answered, show none rather than a browser-computed partition
                    -- whose names would change a moment later
                    Analysis.merge fileAn fb
                        |> (\merged ->
                                if model.analysisFile == Pending then
                                    { merged | communities = [] }

                                else
                                    Analysis.labelCommunities model.docIndex ents merged
                           )
                , personByName =
                    if Dict.isEmpty model.personByName then
                        ents.people |> Dict.values |> List.map (\p -> ( String.toLower p.name, p.id )) |> Dict.fromList

                    else
                        model.personByName
                , docOrder =
                    if List.isEmpty model.docOrder then
                        docs |> Ui.sortDocs "date-asc" |> List.map .id

                    else
                        model.docOrder
            }

        _ ->
            model


{-| The hrefs of the page's main list, for j/k + Enter.
-}
navList : Model -> List String
navList model =
    case ( model.docs, model.entities ) of
        ( Loaded docs, Loaded ents ) ->
            case model.route of
                TerminalR ->
                    PFind.sortedLeads model Dict.empty |> List.take 9 |> List.map PFind.leadHref

                DocsR f ->
                    PDocs.filteredDocs model docs f |> List.map (.id >> docHref)

                PeopleR ->
                    PPerson.filteredPeople model ents
                        |> (if Set.member "people-all" model.showAll then
                                identity

                            else
                                List.take 200
                           )
                        |> List.map (.id >> personHref ents)

                OrgsR ->
                    POrg.filteredOrgs model ents |> List.map (.id >> orgHref ents)

                PersonR id ->
                    case Dict.get id ents.people of
                        Just p ->
                            PPerson.personEntries model p |> List.map (.doc >> .id >> docHref)

                        Nothing ->
                            []

                OrgR id ->
                    case Dict.get id ents.orgs of
                        Just o ->
                            POrg.orgEntries model o |> List.map (.doc >> .id >> docHref)

                        Nothing ->
                            []

                PairR x y ->
                    POrg.pairRows ents x y |> List.map (\( l, r, _ ) -> betweenHref l r)

                BetweenR x y ->
                    case ( Ui.resolvePerson model ents x, Ui.resolvePerson model ents y ) of
                        ( Just px, Just py ) ->
                            PPerson.betweenEntries model ents px py |> List.map (.doc >> .id >> docHref)

                        _ ->
                            []

                NetworkR ->
                    ents.orgPairs |> Dict.toList |> List.sortBy (Tuple.second >> List.length >> negate) |> List.map (\( ( x, y ), _ ) -> pairHref ents x y)

                FindingsR q ->
                    PFind.filteredFindings model q
                        |> List.map
                            (\fd ->
                                case List.head fd.evidence of
                                    Just e ->
                                        if Dict.member e.doc model.docIndex then
                                            docHref e.doc

                                        else
                                            "/findings/?id=" ++ fd.id

                                    Nothing ->
                                        "/findings/?id=" ++ fd.id
                            )

                LeadsR q ->
                    PFind.sortedLeads model q
                        |> List.map
                            (\l ->
                                case List.head l.evidence of
                                    Just d ->
                                        docHref d

                                    Nothing ->
                                        PFind.leadHref l
                            )

                _ ->
                    []

        _ ->
            []


scrollToRow : Int -> Cmd Msg
scrollToRow i =
    Browser.Dom.getElement ("row-" ++ String.fromInt i)
        |> Task.andThen
            (\el ->
                let
                    top =
                        el.element.y

                    vp =
                        el.viewport
                in
                if top < vp.y + 90 || top + el.element.height > vp.y + vp.height - 40 then
                    Browser.Dom.setViewport 0 (top - vp.height / 3)

                else
                    Task.succeed ()
            )
        |> Task.attempt (\_ -> NoOp)


gTarget : String -> Maybe String
gTarget k =
    case k of
        "t" ->
            Just "/"

        "h" ->
            Just "/"

        "d" ->
            Just "/docs/"

        "p" ->
            Just "/people/"

        "o" ->
            Just "/orgs/"

        "g" ->
            Just "/graph/"

        "m" ->
            Just "/matrix/"

        "s" ->
            Just "/timeline/"

        "w" ->
            Just "/flow/"

        "c" ->
            Just "/contribute/"

        "f" ->
            Just "/findings/"

        "l" ->
            Just "/leads/"

        "n" ->
            Just "/network/"

        "$" ->
            Just "/money/"

        _ ->
            Nothing


update : Msg -> Model -> ( Model, Cmd Msg )
update msg model =
    updateRoute msg model |> trackPageView


{-| Report a page view once the user is on a new page and its title is known.

Runs after every update, so it covers navigation (`UrlChanged`) and the first
load alike, and it waits for the data a deep link's title depends on. Typing in
the search box or picking a filter only changes the query string, so it is
not a new page.

-}
trackPageView : ( Model, Cmd Msg ) -> ( Model, Cmd Msg )
trackPageView ( model, cmd ) =
    if model.reporting && model.viewPath /= "" && model.viewPath /= model.sentPath && titleReady model then
        ( { model | sentPath = model.viewPath }
        , Cmd.batch [ cmd, Ports.pageView { path = model.viewPath, title = documentTitle model } ]
        )

    else
        ( model, cmd )


titleReady : Model -> Bool
titleReady model =
    ready model && (model.slugsDone || model.prerendered)


{-| "/graph/" from ".../graph?org=meta": the page, for analytics.
-}
pagePath : Url -> String
pagePath url =
    if String.endsWith "/" url.path then
        url.path

    else
        url.path ++ "/"


updateRoute : Msg -> Model -> ( Model, Cmd Msg )
updateRoute msg model =
    case msg of
        NoOp ->
            ( model, Cmd.none )

        UrlChanged url ->
            let
                route =
                    parseRoute url

                samePage =
                    routeKind route == routeKind model.route

                docQuery =
                    case route of
                        DocsR f ->
                            if String.trim f.q /= String.trim model.docQuery then
                                f.q

                            else
                                model.docQuery

                        _ ->
                            model.docQuery

                -- in-page anchors like #people: stay on the page and scroll
                isAnchor =
                    case url.fragment of
                        Just fr ->
                            not (String.startsWith "/" fr) && fr /= "" && relHref url == model.here

                        Nothing ->
                            False
            in
            if isAnchor then
                ( model
                , Browser.Dom.getElement (Maybe.withDefault "" url.fragment)
                    |> Task.andThen (\el -> Browser.Dom.setViewport 0 (el.element.y - 70))
                    |> Task.attempt (\_ -> NoOp)
                )

            else
                ( (atUrl url >> syncGraph >> redirect)
                    { model
                        | docQuery = docQuery
                        , flash = ""
                        , cmdText =
                            if model.cmdOpen then
                                model.cmdText

                            else
                                ""
                        , cmdSel = 0
                        , cursor =
                            if samePage then
                                model.cursor

                            else
                                -1
                        , hoverNode = ""
                        , selNode =
                            case route of
                                GraphR _ ->
                                    model.selNode

                                _ ->
                                    ""
                        , tlFilter =
                            if samePage then
                                model.tlFilter

                            else
                                "all"
                        , showAll =
                            if samePage then
                                model.showAll

                            else
                                Set.empty
                    }
                , if samePage then
                    revealActiveTab route

                  else
                    Cmd.batch [ Task.perform (\_ -> NoOp) (Browser.Dom.setViewport 0 0), revealActiveTab route ]
                )

        GotDocs (Ok docs) ->
            ( refresh { model | docs = Loaded docs, docIndex = Dict.fromList (List.map (\d -> ( d.id, d )) docs) }, Cmd.none )

        GotDocs (Err e) ->
            ( { model | docs = Failed (httpError e) }, Cmd.none )

        GotEntities (Ok ents) ->
            let
                m2 =
                    refresh { model | entities = Loaded ents }
            in
            ( m2, Cmd.none )

        GotEntities (Err e) ->
            ( { model | entities = Failed (httpError e) }, Cmd.none )

        GotTexts (Ok texts) ->
            ( refresh { model | texts = Loaded texts, lowerTexts = Dict.map (\_ t -> String.toLower t) texts }, Cmd.none )

        GotTexts (Err e) ->
            ( { model | texts = Failed (httpError e) }, Cmd.none )

        GotContexts (Ok c) ->
            ( { model | contexts = Loaded c }, Cmd.none )

        GotContexts (Err e) ->
            ( { model | contexts = Failed (httpError e) }, Cmd.none )

        GotEOrgs r ->
            ( { model | eOrgs = optResult (Result.map .orgs r), interlocks = r |> Result.map .interlocks |> Result.withDefault model.interlocks }, Cmd.none )

        GotEPeople r ->
            ( { model | ePeople = optResult r }, Cmd.none )

        GotFindings r ->
            ( { model | findings = optResult r }, Cmd.none )

        GotAnalysis r ->
            ( refresh { model | analysisFile = optResult r }, Cmd.none )

        GotSlugs (Ok slugs) ->
            -- links to the pre-rendered pages; the person at /people/<id>/ may have one
            ( redirect (refresh { model | slugs = slugs, slugsDone = True }), Cmd.none )

        GotSlugs (Err _) ->
            ( redirect { model | slugsDone = True }, Cmd.none )

        Reload ->
            ( { model | flash = "Reloading enrichment files…" }, fetchEnriched )

        SetDocQuery s ->
            let
                f =
                    currentFilters model
            in
            ( go (Replace (docsHref { f | q = String.trim s })) { model | docQuery = s, cursor = -1 }, Cmd.none )

        SetFilters f ->
            ( go (Replace (docsHref f)) { model | cursor = -1 }, Cmd.none )

        SetPeopleQuery s ->
            ( { model | peopleQuery = s, cursor = -1 }, Cmd.none )

        SetPeopleOrg s ->
            ( { model | peopleOrg = s, cursor = -1 }, Cmd.none )

        SetOrgQuery s ->
            ( { model | orgQuery = s, cursor = -1 }, Cmd.none )

        SetHighlight s ->
            ( { model | highlight = s }, Cmd.none )

        SetTlFilter s ->
            ( { model | tlFilter = s, cursor = -1 }, Cmd.none )

        ShowAll k ->
            ( { model | showAll = Set.insert k model.showAll }, Cmd.none )

        OpenDoc id ->
            ( go (Push (docHref id)) { model | highlight = String.trim model.docQuery }, Cmd.none )

        GoTo href ->
            ( go (Push href) model, Cmd.none )

        ReplaceUrl href ->
            ( go (Replace href) { model | cursor = -1 }, Cmd.none )

        SetNoteText key txt ->
            let
                note =
                    Dict.get key model.notes |> Maybe.withDefault Notes.emptyNote
            in
            withNotes (Dict.insert key { note | text = txt } model.notes) model

        DraftName s ->
            let
                d =
                    model.draft
            in
            ( { model | draft = { d | name = s } }, Cmd.none )

        DraftKind s ->
            let
                d =
                    model.draft
            in
            ( { model | draft = { d | kind = s } }, Cmd.none )

        DraftAmount s ->
            let
                d =
                    model.draft
            in
            ( { model | draft = { d | amount = s } }, Cmd.none )

        DraftSource s ->
            let
                d =
                    model.draft
            in
            ( { model | draft = { d | source = s } }, Cmd.none )

        AddFunder key ->
            if String.trim model.draft.name == "" then
                ( { model | flash = "Give the funder a name first." }, Cmd.none )

            else
                let
                    note =
                        Dict.get key model.notes |> Maybe.withDefault Notes.emptyNote

                    d =
                        model.draft

                    clean =
                        { d | name = String.trim d.name, amount = String.trim d.amount, source = String.trim d.source }

                    ( m2, cmd ) =
                        withNotes (Dict.insert key { note | funders = note.funders ++ [ clean ] } model.notes) model
                in
                ( { m2 | draft = { clean | name = "", amount = "", source = "" }, flash = "" }, cmd )

        RemoveFunder key idx ->
            case Dict.get key model.notes of
                Just note ->
                    withNotes (Dict.insert key { note | funders = List.take idx note.funders ++ List.drop (idx + 1) note.funders } model.notes) model

                Nothing ->
                    ( model, Cmd.none )

        ExportNotes ->
            ( model, File.Download.string "usaid-explorer-notes.json" "application/json" (E.encode 2 (Notes.encode model.notes)) )

        ImportNotes ->
            ( model, File.Select.file [ "application/json", ".json" ] NotesFileSelected )

        NotesFileSelected file ->
            ( model, Task.perform NotesFileLoaded (File.toString file) )

        NotesFileLoaded s ->
            case D.decodeString Notes.decoder s of
                Ok incoming ->
                    let
                        ( m2, cmd ) =
                            withNotes (Notes.merge incoming model.notes) model
                    in
                    ( { m2 | flash = "Imported notes for " ++ String.fromInt (Dict.size incoming) ++ " entities." }, cmd )

                Err e ->
                    ( { model | flash = "Import failed: " ++ D.errorToString e }, Cmd.none )

        NotesReplaced v ->
            case D.decodeValue Notes.decoder v of
                Ok notes ->
                    ( { model | notes = notes }, Cmd.none )

                Err _ ->
                    ( model, Cmd.none )

        -- COMMAND BAR
        CmdInput s ->
            let
                -- the "/" or ":" that focused the bar must not land in it
                clean =
                    if model.cmdSlash && (s == model.cmdText ++ "/" || s == model.cmdText ++ ":") then
                        model.cmdText

                    else if model.cmdText == "" && (String.startsWith "/" s || String.startsWith ":" s) then
                        String.dropLeft 1 s

                    else
                        s
            in
            ( { model | cmdText = clean, cmdSel = 0, cmdOpen = True, cmdSlash = False }, Cmd.none )

        CmdFocus on ->
            ( { model | cmdOpen = on }, Cmd.none )

        CmdKey k ->
            let
                items =
                    CmdBar.suggestions model

                n =
                    List.length items
            in
            case k of
                "ArrowDown" ->
                    ( { model | cmdSel = modBy (Basics.max 1 n) (model.cmdSel + 1) }, Cmd.none )

                "Tab" ->
                    ( { model | cmdSel = modBy (Basics.max 1 n) (model.cmdSel + 1) }, Cmd.none )

                "ArrowUp" ->
                    ( { model | cmdSel = modBy (Basics.max 1 n) (model.cmdSel - 1) }, Cmd.none )

                "Escape" ->
                    ( { model | cmdText = "", cmdOpen = False, cmdSlash = False }, Task.attempt (\_ -> NoOp) (Browser.Dom.blur "cmd") )

                "Enter" ->
                    case List.drop (clamp 0 (Basics.max 0 (n - 1)) model.cmdSel) items |> List.head of
                        Just it ->
                            update (CmdPick it.href) model

                        Nothing ->
                            if String.trim model.cmdText /= "" then
                                update (CmdPick (docsHref { emptyFilters | q = String.trim model.cmdText })) model

                            else
                                ( model, Cmd.none )

                _ ->
                    ( model, Cmd.none )

        CmdPick href ->
            let
                closed =
                    { model | cmdText = "", cmdOpen = False, cmdSel = 0 }

                blur =
                    Task.attempt (\_ -> NoOp) (Browser.Dom.blur "cmd")
            in
            case href of
                "!help" ->
                    ( { closed | help = True }, blur )

                "!reload" ->
                    ( { closed | flash = "Reloading enrichment files…" }, Cmd.batch [ blur, fetchEnriched ] )

                _ ->
                    ( go (Push href) closed, blur )

        KeyDown ev ->
            handleKey ev model

        ToggleHelp ->
            ( { model | help = not model.help }, Cmd.none )

        SetActMode m ->
            ( { model | actMode = m }, Cmd.none )

        SetCursor i ->
            ( { model | cursor = i }, Cmd.none )

        Tick ->
            case model.route of
                GraphR _ ->
                    if model.layout.key /= "" && not (Graph.done model.layout) then
                        -- iterate off-screen; only the settled picture is drawn
                        let
                            l2 =
                                Graph.stepFrame model.layout
                        in
                        ( { model
                            | layout = l2
                            , layoutCache =
                                if Graph.done l2 then
                                    Dict.insert l2.key l2 model.layoutCache

                                else
                                    model.layoutCache
                          }
                        , Cmd.none
                        )

                    else
                        ( syncGraph model, Cmd.none )

                _ ->
                    ( model, Cmd.none )

        HoverNode id ->
            if model.pointer == "touch" || model.pointer == "pen" then
                -- touch browsers emulate mouseover on tap; selection
                -- is handled by NodeClick instead
                ( model, Cmd.none )

            else
                ( { model | hoverNode = id }, Cmd.none )

        NodeClick id ->
            if model.pointer == "touch" || model.pointer == "pen" then
                ( { model | selNode = id, hoverNode = "" }, Cmd.none )

            else
                ( go (Push (personHrefIn model id)) model, Cmd.none )

        SelectNode id ->
            ( { model | selNode = id, hoverNode = "" }, Cmd.none )

        SetPointer t ->
            ( { model
                | pointer = t
                , hoverNode =
                    if t == "mouse" then
                        model.hoverNode

                    else
                        ""
              }
            , Cmd.none
            )

        Resized w ->
            let
                mob =
                    w <= 760

                l =
                    model.layout
            in
            if mob == model.mobile then
                ( model, Cmd.none )

            else
                -- the graph canvas changes shape: look up / build the
                -- layout for the new one
                ( syncGraph { model | mobile = mob, layout = { l | key = "" } }, Cmd.none )


optResult : Result Http.Error a -> Opt a
optResult r =
    case r of
        Ok v ->
            Have v

        Err e ->
            Absent (optError e)


handleKey : KeyEvent -> Model -> ( Model, Cmd Msg )
handleKey ev model =
    if ev.mod then
        ( model, Cmd.none )

    else if ev.typing then
        ( model, Cmd.none )

    else if model.help && (ev.key == "Escape" || ev.key == "?") then
        ( { model | help = False }, Cmd.none )

    else if model.gPending then
        case gTarget ev.key of
            Just href ->
                ( go (Push href) { model | gPending = False }, Cmd.none )

            Nothing ->
                ( { model | gPending = False }, Cmd.none )

    else
        let
            items =
                navList model

            n =
                List.length items

            move d =
                let
                    c =
                        if model.cursor < 0 then
                            if d > 0 then
                                0

                            else
                                n - 1

                        else
                            clamp 0 (n - 1) (model.cursor + d)
                in
                if n == 0 then
                    ( model, Cmd.none )

                else
                    ( { model | cursor = c }, scrollToRow c )
        in
        case ev.key of
            "/" ->
                ( { model | cmdOpen = True, cmdSlash = True }, Task.attempt (\_ -> NoOp) (Browser.Dom.focus "cmd") )

            ":" ->
                ( { model | cmdOpen = True, cmdSlash = True }, Task.attempt (\_ -> NoOp) (Browser.Dom.focus "cmd") )

            "g" ->
                ( { model | gPending = True }, Cmd.none )

            "?" ->
                ( { model | help = not model.help }, Cmd.none )

            "Escape" ->
                ( { model | help = False, cursor = -1 }, Cmd.none )

            "j" ->
                move 1

            "k" ->
                move -1

            "Enter" ->
                case List.drop model.cursor items |> List.head of
                    Just href ->
                        if model.cursor >= 0 then
                            ( go (Push href) model, Cmd.none )

                        else
                            ( model, Cmd.none )

                    Nothing ->
                        ( model, Cmd.none )

            "o" ->
                handleKey { ev | key = "Enter" } model

            "h" ->
                ( go Back model, Cmd.none )

            "]" ->
                case model.route of
                    DocR id ->
                        case PDocs.neighbors model id of
                            ( _, Just next ) ->
                                ( go (Push (docHref next)) model, Cmd.none )

                            _ ->
                                ( model, Cmd.none )

                    _ ->
                        ( model, Cmd.none )

            "[" ->
                case model.route of
                    DocR id ->
                        case PDocs.neighbors model id of
                            ( Just prev, _ ) ->
                                ( go (Push (docHref prev)) model, Cmd.none )

                            _ ->
                                ( model, Cmd.none )

                    _ ->
                        ( model, Cmd.none )

            _ ->
                ( model, Cmd.none )



-- VIEW


view : Model -> Browser.Document Msg
view model =
    { title = documentTitle model
    , body =
        [ header [ class "top" ]
            [ a [ href "/", class "brand" ] [ span [ class "stamp" ] [ text "USAID//FILES" ], span [ class "brand-sub" ] [ text "research terminal" ] ]
            , CmdBar.view model
            , a [ href "/contribute/", class "contribbtn", title "Know something about these documents? Post it on X with #usaidfilesnet (g c)" ] [ span [ class "cb-plus" ] [ text "+" ], span [ class "cb-label" ] [ text "Contribute" ] ]
            , button [ class "helpbtn", onClick ToggleHelp, title "Keyboard shortcuts (?)" ] [ text "?" ]
            ]
        , nav [ class "tabs", id "tabs" ]
            [ tab "/" "t" "Terminal" (isRoute "terminal" model.route)
            , tab "/docs/" "d" "Docs" (isDocs model.route)
            , tab "/people/" "p" "People" (isPeople model.route)
            , tab "/orgs/" "o" "Orgs" (isOrgs model.route)
            , tab "/graph/" "g" "Graph" (isRoute "graph" model.route)
            , tab "/matrix/" "m" "Matrix" (isRoute "matrix" model.route)
            , tab "/timeline/" "s" "Lanes" (isRoute "timeline" model.route)
            , tab "/money/" "$" "Money" (model.route == MoneyR)
            , tab "/flow/" "w" "Flow" (isRoute "flow" model.route)
            , tab "/findings/" "f" "Findings" (isRoute "findings" model.route)
            , tab "/leads/" "l" "Leads" (isRoute "leads" model.route)
            , tab "/network/" "n" "Who↔whom" (isNetwork model.route)
            , tab "/contribute/" "c" "Contribute" (model.route == ContributeR)
            ]
        , main_ []
            [ viewRoute model
            , div [ class "pagefoot" ]
                [ text "Found an error, a source, a new connection? "
                , a [ href (postOnXUrl model), target "_blank", rel "noopener" ] [ text "Post it on X with #usaidfilesnet" ]
                , text ". We check every tagged post against the documents, reply, and credit research we add. "
                , a [ href "/contribute/" ] [ text "How it works" ]
                ]
            ]
        , footer [ class "statusbar" ]
            ((if model.prerendered then
                -- a pre-rendered page holds only its own slice of the data
                [ span [ class "sb-item ok", title "This page was rendered at build time with the data it shows" ] [ span [ class "sb-dot" ] [], text "page", span [ class "sb-v" ] [ text "static" ] ]
                , a [ href "/", class "sb-hint", title "The interactive explorer loads the whole archive" ] [ text "open the full explorer" ]
                ]

              else
                [ statusItem "docs" (statusOf model.docs)
                , statusItem "entities" (statusOf model.entities)
                , statusItem "contexts" (statusOf model.contexts)
                , statusItem "texts" (statusOf model.texts)
                , statusItem2 "org profiles" "orgs.json: researched public-record profiles / organizations in the archive" (optStatusOf model.eOrgs Dict.size (entCount .orgs) model)
                , statusItem2 "bios" "people.json: researched public-record bios / people in the archive" (optStatusOf model.ePeople Dict.size (entCount .people) model)
                , statusItem2 "findings" "findings.json: claims checked + own leads" (optStatus model.findings List.length)
                , statusItem2 "metrics" "analysis.json: people with network metrics" (optStatusOf model.analysisFile (\a -> Dict.size a.metrics) (entCount .people) model)
                , button [ class "sb-btn", onClick Reload, title "Re-fetch the enrichment files" ] [ text "↻ reload" ]
                ]
             )
                ++ [ span [ class "sb-grow" ] []
                   , if model.gPending then
                        span [ class "sb-g" ] [ text "g…" ]

                     else
                        text ""
                   , span [ class "sb-hint" ] [ text "/ command · j k ⏎ · g+key jump · ? help" ]
                   , a [ href "/docs/", class "sb-hint", title "Static page for every document" ] [ text "all documents" ]
                   , a [ href "/llms.txt", class "sb-hint" ] [ text "llms.txt" ]
                   , a [ href "/contribute/", class "sb-hint", title "Post corrections, sources, leads and ideas on X with #usaidfilesnet" ] [ text "contribute: #usaidfilesnet" ]
                   ]
            )
        , if model.help then
            helpOverlay

          else
            text ""
        ]
    }


tab : String -> String -> String -> Bool -> Html Msg
tab href_ key label active =
    a [ href href_, id ("tab-" ++ tabOf_ href_), classList [ ( "tab", True ), ( "on", active ) ], title ("g " ++ key) ] [ span [ class "tk" ] [ text key ], text label ]


tabOf_ : String -> String
tabOf_ href_ =
    if href_ == "/" then
        "terminal"

    else
        String.replace "/" "" href_


statusOf : Status a -> ( String, String )
statusOf s =
    case s of
        Loading ->
            ( "…", "ld" )

        Failed e ->
            ( "ERR " ++ e, "err" )

        Loaded _ ->
            ( "OK", "ok" )


optStatus : Opt a -> (a -> Int) -> ( String, String )
optStatus o size =
    case o of
        Pending ->
            ( "…", "ld" )

        Absent why ->
            ( why, "miss" )

        Have a ->
            ( String.fromInt (size a), "ok" )


entCount : (Entities -> Dict String a) -> Model -> Maybe Int
entCount pick model =
    case model.entities of
        Loaded ents ->
            Just (Dict.size (pick ents))

        _ ->
            Nothing


{-| "428/644": how many of the archive's entities the file covers.
-}
optStatusOf : Opt a -> (a -> Int) -> (Model -> Maybe Int) -> Model -> ( String, String )
optStatusOf o size total model =
    case ( optStatus o size, o ) of
        ( ( v, cls ), Have _ ) ->
            case total model of
                Just t ->
                    ( v ++ "/" ++ String.fromInt t, cls )

                Nothing ->
                    ( v, cls )

        ( other, _ ) ->
            other


{-| A new X post with this page's link and the contribution hashtag filled in.
Posts tagged #usaidfilesnet are collected, checked against the documents and
answered (see CONTRIBUTING.md).
-}
postOnXUrl : Model -> String
postOnXUrl model =
    let
        t =
            pageTitle model

        pageName =
            if String.endsWith " · " t then
                String.dropRight 3 t

            else
                t

        path =
            if model.here == "" then
                -- pre-rendered pages only know their path
                model.viewPath

            else
                model.here
    in
    Ui.xPostUrl pageName path


statusItem2 : String -> String -> ( String, String ) -> Html msg
statusItem2 label tip ( v, cls ) =
    span [ class ("sb-item " ++ cls), title (tip ++ ": " ++ v) ] [ span [ class "sb-dot" ] [], text label, span [ class "sb-v" ] [ text v ] ]


statusItem : String -> ( String, String ) -> Html msg
statusItem label ( v, cls ) =
    span [ class ("sb-item " ++ cls), title (label ++ ": " ++ v) ] [ span [ class "sb-dot" ] [], text label, span [ class "sb-v" ] [ text v ] ]


{-| Make model.layout match the graph route's people: reuse it when the spec
is unchanged, take a finished layout from the cache, or start a new one
(which Tick then iterates). Waits for analysis.json, whose weights and
communities decide who is shown.
-}
syncGraph : Model -> Model
syncGraph model =
    case ( model.route, model.entities, model.docs ) of
        ( GraphR q, Loaded ents, Loaded _ ) ->
            if model.analysisFile == Pending then
                model

            else
                let
                    ( key0, nodes, edges ) =
                        PViz.graphSpec model ents q

                    key =
                        key0
                            ++ (if model.mobile then
                                    "|m"

                                else
                                    "|d"
                               )
                in
                if key == model.layout.key then
                    model

                else
                    case Dict.get key model.layoutCache of
                        Just cached ->
                            { model | layout = cached }

                        Nothing ->
                            { model | layout = Graph.init key (graphDims model) nodes edges }

        _ ->
            model


graphDims : Model -> ( Float, Float )
graphDims model =
    if model.mobile then
        ( Graph.mobileWidth, Graph.mobileHeight )

    else
        ( Graph.width, Graph.height )


{-| Scroll the (horizontally scrolling, on phones) tab strip so the active
tab is in view.
-}
revealActiveTab : Route -> Cmd Msg
revealActiveTab route =
    Task.map2 Tuple.pair (Browser.Dom.getElement ("tab-" ++ tabOf route)) (Browser.Dom.getViewportOf "tabs")
        |> Task.andThen
            (\( el, nav ) ->
                let
                    left =
                        el.element.x + nav.viewport.x

                    target =
                        left - (nav.viewport.width - el.element.width) / 2
                in
                if nav.scene.width <= nav.viewport.width + 1 then
                    Task.succeed ()

                else
                    Browser.Dom.setViewportOf "tabs" (Basics.max 0 target) 0
            )
        |> Task.attempt (\_ -> NoOp)


tabOf : Route -> String
tabOf r =
    if isDocs r then
        "docs"

    else if isPeople r then
        "people"

    else if isOrgs r then
        "orgs"

    else if isNetwork r then
        "network"

    else if r == MoneyR then
        "money"

    else
        routeKind r


helpOverlay : Html Msg
helpOverlay =
    div [ class "overlay", onClick ToggleHelp ]
        [ div [ class "help", stopPropagationOn "click" (D.succeed ( NoOp, True )) ]
            [ div [ class "pnl-h" ] [ span [ class "pnl-code" ] [ text "HELP" ], h3 [] [ text "Keyboard & commands" ], div [ class "pnl-x" ] [ button [ class "x", onClick ToggleHelp ] [ text "×" ] ] ]
            , div [ class "help-cols" ]
                [ div []
                    [ h4 [] [ text "Anywhere" ]
                    , keyRow "/  or  :" "focus the command bar"
                    , keyRow "j / k" "move down / up the page's main list"
                    , keyRow "⏎  or  o" "open the selected row"
                    , keyRow "h" "back"
                    , keyRow "[ / ]" "previous / next document (reader)"
                    , keyRow "?" "this help · esc closes"
                    , h4 [] [ text "Jump: g then…" ]
                    , keyRow "g t" "terminal dashboard"
                    , keyRow "g d · g p · g o" "documents · people · orgs"
                    , keyRow "g g · g m · g s" "graph · matrix · swimlanes"
                    , keyRow "g $ · g w" "money (funders, interlocks, notebook) · flow"
                    , keyRow "g f · g l · g n" "findings · leads · who↔whom"
                    ]
                , div []
                    [ h4 [] [ text "Command bar" ]
                    , keyRow "zakem" "fuzzy: people, orgs, docs, pages"
                    , keyRow "p zakem" "person"
                    , keyRow "org gdi" "organization"
                    , keyRow "d 063" "document by id or title"
                    , keyRow "q trusted partner" "full-text search"
                    , keyRow "between zakem rogers" "what two people share"
                    , keyRow "net meta usaid" "contacts between two orgs"
                    , keyRow "graph meta" "network graph around an org"
                    , keyRow "m 2022-06" "documents in a month"
                    , keyRow "f censorship" "findings about a topic"
                    , keyRow "reload" "re-fetch enrichment files"
                    ]
                ]
            ]
        ]


keyRow : String -> String -> Html msg
keyRow k d =
    div [ class "keyrow" ] [ span [ class "kbd" ] [ text k ], span [] [ text d ] ]


isRoute : String -> Route -> Bool
isRoute k r =
    routeKind r == k


{-| The page's <title>. The pre-rendered pages for these views get the same
titles from scripts/page\_index.py (VIEW\_TITLES, pair titles).
-}
documentTitle : Model -> String
documentTitle model =
    pageTitle model ++ "The USAID Files"


pageTitle : Model -> String
pageTitle model =
    let
        named f =
            case model.entities of
                Loaded ents ->
                    f ents |> Maybe.map (\s -> s ++ " · ") |> Maybe.withDefault ""

                _ ->
                    ""

        personNamed ents id =
            Ui.resolvePerson model ents id |> Maybe.map .name
    in
    case model.route of
        TerminalR ->
            ""

        DocsR f ->
            if String.trim f.q == "" then
                "All documents · "

            else
                "“" ++ String.trim f.q ++ "” · Documents · "

        DocR id ->
            Dict.get id model.docIndex |> Maybe.map (\x -> x.title ++ " · ") |> Maybe.withDefault ""

        PeopleR ->
            "People · "

        PersonR id ->
            named (\ents -> Dict.get id ents.people |> Maybe.map .name)

        OrgsR ->
            "Organizations · "

        OrgR id ->
            named (\ents -> Dict.get id ents.orgs |> Maybe.map .name)

        NetworkR ->
            "Who talks to whom · "

        PairR x y ->
            named (\ents -> Maybe.map2 (\a b -> a.name ++ " ↔ " ++ b.name) (Dict.get x ents.orgs) (Dict.get y ents.orgs))

        BetweenR x y ->
            named (\ents -> Maybe.map2 (\a b -> a ++ " ↔ " ++ b) (personNamed ents x) (personNamed ents y))

        MoneyR ->
            "Money trail · "

        GraphR _ ->
            "Network graph · "

        MatrixR _ ->
            "Org × org matrix · "

        TimelineR _ ->
            "Timeline lanes · "

        FlowR _ ->
            "Money flow · "

        FindingsR _ ->
            "Findings · "

        LeadsR _ ->
            "Leads · "

        ContributeR ->
            "Contribute · "

        NotFound ->
            "Not found · "


isDocs : Route -> Bool
isDocs r =
    case r of
        DocsR _ ->
            True

        DocR _ ->
            True

        _ ->
            False


isPeople : Route -> Bool
isPeople r =
    case r of
        PeopleR ->
            True

        PersonR _ ->
            True

        BetweenR _ _ ->
            True

        _ ->
            False


isOrgs : Route -> Bool
isOrgs r =
    case r of
        OrgsR ->
            True

        OrgR _ ->
            True

        _ ->
            False


isNetwork : Route -> Bool
isNetwork r =
    case r of
        NetworkR ->
            True

        PairR _ _ ->
            True

        _ ->
            False


viewRoute : Model -> Html Msg
viewRoute model =
    case ( model.route, model.docs, model.entities ) of
        -- needs no data, so the pre-rendered page has all of it
        ( ContributeR, _, _ ) ->
            PContribute.view model

        _ ->
            viewRouteData model


viewRouteData : Model -> Html Msg
viewRouteData model =
    case ( model.docs, model.entities ) of
        ( Failed e, _ ) ->
            errorBox e

        ( _, Failed e ) ->
            errorBox e

        ( Loaded docs, Loaded ents ) ->
            viewLoaded model docs ents

        _ ->
            div [ class "boot" ]
                [ div [] [ text "USAID//FILES research terminal" ]
                , div [] [ text ("> docs.json ........ " ++ Tuple.first (statusOf model.docs)) ]
                , div [] [ text ("> entities.json .... " ++ Tuple.first (statusOf model.entities)) ]
                , div [] [ text "> contexts.json, texts.json stream in the background" ]
                , div [ class "cursor-blink" ] [ text "_" ]
                ]


viewLoaded : Model -> List Doc -> Entities -> Html Msg
viewLoaded model docs ents =
    case model.route of
        TerminalR ->
            Terminal.view model ents docs

        DocsR f ->
            PDocs.viewDocs model ents docs f

        DocR id ->
            case Dict.get id model.docIndex of
                Just d ->
                    PDocs.viewDoc model ents d

                Nothing ->
                    notFound

        PeopleR ->
            PPerson.viewPeople model ents

        PersonR id ->
            case Ui.resolvePerson model ents id of
                Just person ->
                    PPerson.viewPerson model ents docs person

                Nothing ->
                    notFound

        OrgsR ->
            POrg.viewOrgs model ents

        OrgR id ->
            case Dict.get id ents.orgs of
                Just o ->
                    POrg.viewOrg model ents docs o

                Nothing ->
                    notFound

        NetworkR ->
            POrg.viewNetwork model ents

        PairR x y ->
            POrg.viewPair model ents x y

        BetweenR x y ->
            case ( Ui.resolvePerson model ents x, Ui.resolvePerson model ents y ) of
                ( Just px, Just py ) ->
                    PPerson.viewBetween model ents px py

                _ ->
                    notFound

        MoneyR ->
            POrg.viewMoney model ents

        GraphR q ->
            PViz.viewGraph model ents q

        MatrixR q ->
            PViz.viewMatrix model ents q

        TimelineR q ->
            PViz.viewTimelinePage model ents q

        FlowR q ->
            PViz.viewFlow model ents q

        FindingsR q ->
            PFind.viewFindings model ents q

        LeadsR q ->
            PFind.viewLeads model ents q

        ContributeR ->
            PContribute.view model

        NotFound ->
            notFound


errorBox : String -> Html msg
errorBox e =
    div [ class "error" ]
        [ h2 [] [ text "Couldn't load data" ]
        , p [] [ text e ]
        , p [] [ text "Run ", code [] [ text "site/build.sh --serve" ], text " from the repo." ]
        ]


notFound : Html msg
notFound =
    div [ class "error" ] [ h2 [] [ text "Not found" ], a [ href "/" ] [ text "Back to the terminal" ] ]


personHrefIn : Model -> String -> String
personHrefIn model id =
    case model.entities of
        Loaded ents ->
            personHref ents id

        _ ->
            explorerPersonHref id
