module CmdBar exposing (Item, suggestions, view)

{-| The command bar: fuzzy jump to any person, org or document, plus verbs
like `org gdi`, `p zakem`, `q trusted partner`, `between zakem rogers`.
-}

import Data exposing (Doc, Entities)
import Dict
import Fuzzy
import Html exposing (..)
import Html.Attributes exposing (..)
import Html.Events exposing (..)
import Json.Decode as D
import Types exposing (..)
import Ui
import Url


type alias Item =
    { kind : String, label : String, sub : String, href : String, score : Int }


pages : List ( List String, String, String )
pages =
    [ ( [ "terminal", "home", "dash" ], "Terminal dashboard", "/" )
    , ( [ "docs", "documents", "search" ], "Documents", "/docs/" )
    , ( [ "people", "persons" ], "People", "/people/" )
    , ( [ "orgs", "organizations" ], "Organizations", "/orgs/" )
    , ( [ "graph", "network graph", "force" ], "Network graph", "/graph/" )
    , ( [ "matrix", "heatmap", "adjacency" ], "Org × org matrix", "/matrix/" )
    , ( [ "timeline", "swimlanes", "lanes" ], "Org swimlane timeline", "/timeline/" )
    , ( [ "flow", "sankey", "money flow" ], "Flow: funders → orgs ← federal awards (Sankey)", "/flow/" )
    , ( [ "findings", "claims", "fact check" ], "Findings: claims vs. evidence", "/findings/" )
    , ( [ "leads", "analysis", "spikes", "brokers" ], "Leads & analysis", "/leads/" )
    , ( [ "network", "who talks", "pairs" ], "Who talks to whom (tables)", "/network/" )
    , ( [ "contribute", "help", "submit", "correction", "usaidfilesnet" ], "Contribute (post on X with #usaidfilesnet)", "/contribute/" )
    , ( [ "money", "notes", "money trail", "funders", "interlocks", "notebook", "board" ], "Money: shared funders, board interlocks, notebook", "/money/" )
    , ( [ "help", "keys", "shortcuts" ], "Keyboard shortcuts & commands", "!help" )
    , ( [ "reload", "refresh" ], "Reload enrichment files", "!reload" )
    ]


pageKeys : String -> String
pageKeys href_ =
    pages |> List.filter (\( _, _, h ) -> h == href_) |> List.concatMap (\( ks, _, _ ) -> ks) |> String.join " "


personItems : Entities -> String -> List Item
personItems ents q =
    ents.people
        |> Dict.values
        |> List.filterMap
            (\p ->
                Fuzzy.score q p.name
                    |> Maybe.map
                        (\s ->
                            Item "PER"
                                p.name
                                ((Data.orgOf ents p |> Maybe.map .name |> Maybe.withDefault "") ++ " · " ++ String.fromInt (Ui.docCount p) ++ " docs")
                                (personHref ents p.id)
                                (s + Basics.min 40 (Ui.docCount p))
                        )
            )


orgItems : Entities -> String -> List Item
orgItems ents q =
    ents.orgs
        |> Dict.values
        |> List.filterMap
            (\o ->
                let
                    top =
                        [ Fuzzy.score q o.name, Fuzzy.score q o.id |> Maybe.map (\s -> s + 20) ]
                            ++ List.map (Fuzzy.score q) o.domains
                            |> List.filterMap identity
                            |> List.maximum
                in
                top
                    |> Maybe.map
                        (\s ->
                            Item "ORG" o.name (Data.categoryLabel o.category ++ " · " ++ String.fromInt (List.length o.docs) ++ " docs") (orgHref ents o.id) (s + 15 + Basics.min 40 (List.length o.docs))
                        )
            )


docItems : List Doc -> String -> List Item
docItems docs q =
    let
        lq =
            String.toLower (String.trim q)

        -- "63" means 063: ids are zero-padded to three digits
        num =
            if lq /= "" && String.all Char.isDigit lq then
                String.padLeft 3 '0' lq

            else
                lq

        exact d =
            if String.toLower d.id == lq then
                Just 20000

            else if num /= "" && String.endsWith ("-" ++ num) (String.toLower d.id) then
                -- every batch with this number, so "d 063" lists both
                Just 15000

            else
                Nothing
    in
    docs
        |> List.filterMap
            (\d ->
                [ exact d, Fuzzy.score q d.title, Fuzzy.score q d.id |> Maybe.map (\s -> s + 30) ]
                    |> List.filterMap identity
                    |> List.maximum
                    |> Maybe.map (\s -> Item "DOC" (d.id ++ "  " ++ d.title) (Ui.orDash d.date ++ " · " ++ d.type_ ++ " · " ++ String.fromInt d.pages ++ "pp") (docHref d.id) (s - 25))
            )


pageItems : String -> List Item
pageItems q =
    pages
        |> List.filterMap
            (\( keys, label, href_ ) ->
                (label :: keys)
                    |> List.filterMap (Fuzzy.score q)
                    |> List.maximum
                    |> Maybe.map (\s -> Item "CMD" label "" href_ (s + 30))
            )


best : Int -> List Item -> List Item
best n =
    List.sortBy (.score >> negate) >> List.take n


{-| Split words into two names, trying every split point; return the best
pair of matches.
-}
twoWay : (String -> List Item) -> List String -> Maybe ( Item, Item )
twoWay find words =
    List.range 1 (List.length words - 1)
        |> List.filterMap
            (\k ->
                case ( best 1 (find (String.join " " (List.take k words))), best 1 (find (String.join " " (List.drop k words))) ) of
                    ( [ x ], [ y ] ) ->
                        if x.href /= y.href then
                            Just ( x, y, x.score + y.score )

                        else
                            Nothing

                    _ ->
                        Nothing
            )
        |> List.sortBy (\( _, _, s ) -> negate s)
        |> List.head
        |> Maybe.map (\( x, y, _ ) -> ( x, y ))


withScore : Int -> Item -> Item
withScore s it =
    { it | score = s }


{-| The person or org id behind an item's href: "/people/<id>/" (or
"/orgs/<id>/") in the explorer, or "/person/<slug>/" for someone with a
pre-rendered page.
-}
idOf : Entities -> String -> String -> String
idOf ents kind href_ =
    let
        explorerPrefix =
            if kind == "person" then
                "/people/"

            else
                "/orgs/"

        slugs =
            if kind == "person" then
                ents.slugs.people

            else
                ents.slugs.orgs
    in
    if String.startsWith explorerPrefix href_ then
        String.dropLeft (String.length explorerPrefix) href_ |> String.replace "/" "" |> Url.percentDecode |> Maybe.withDefault href_

    else
        let
            slug =
                href_ |> String.dropLeft (String.length kind + 2) |> String.replace "/" ""
        in
        Dict.foldl
            (\id s acc ->
                if s == slug then
                    id

                else
                    acc
            )
            slug
            slugs


suggestions : Model -> List Item
suggestions model =
    case ( model.entities, model.docs ) of
        ( Loaded ents, Loaded docs ) ->
            let
                raw =
                    String.trim model.cmdText

                words =
                    String.words raw

                verb =
                    List.head words |> Maybe.withDefault "" |> String.toLower

                rest =
                    String.join " " (List.drop 1 words)

                restWords =
                    List.drop 1 words

                searchItem q =
                    Item "QRY" ("Full-text search: " ++ q) "whole words, ANDed · \"phrase\" · a OR b · -x" (docsHref { emptyFilters | q = q, sort = "date-asc" }) 10000

                -- a verb with no match says so and offers a docs search
                -- instead of silently searching for the verb itself
                orNone what items =
                    if List.isEmpty items then
                        [ Item "NONE" ("no " ++ what ++ " named \"" ++ rest ++ "\"") "⏎ searches the documents instead" (docsHref { emptyFilters | q = Ui.phraseQ rest, sort = "date-asc" }) 0
                        , searchItem (Ui.phraseQ rest)
                        ]

                    else
                        items

                -- substring hits on a label (not scattered letters)
                strong it =
                    let
                        hay =
                            String.toLower (it.label ++ " " ++ it.href ++ " " ++ pageKeys it.href)
                    in
                    List.all (\w -> String.contains w hay) (String.words (String.toLower raw))
            in
            if raw == "" then
                pageItems "" |> List.take 12

            else if List.member verb [ "p", "person", "who" ] && rest /= "" then
                orNone "person" (best 12 (personItems ents rest))

            else if List.member verb [ "o", "org" ] && rest /= "" then
                orNone "org" (best 12 (orgItems ents rest))

            else if List.member verb [ "d", "doc" ] && rest /= "" then
                orNone "document" (best 12 (docItems docs rest))

            else if List.member verb [ "q", "s", "search", "find", "grep" ] && rest /= "" then
                searchItem rest :: best 8 (docItems docs rest)

            else if List.member verb [ "between", "bw", "b", "pp" ] && List.length restWords >= 2 then
                case twoWay (personItems ents) restWords of
                    Just ( x, y ) ->
                        [ Item "PAIR" (x.label ++ " ↔ " ++ y.label) "everything the two share, with quotes" (betweenHref (idOf ents "person" x.href) (idOf ents "person" y.href)) 10000 ]

                    Nothing ->
                        []

            else if List.member verb [ "net", "pair", "oo", "orgs" ] && List.length restWords >= 2 then
                case twoWay (orgItems ents) restWords of
                    Just ( x, y ) ->
                        [ Item "PAIR" (x.label ++ " ↔ " ++ y.label) "all person-to-person contacts between the two orgs" (pairHref ents (idOf ents "org" x.href) (idOf ents "org" y.href)) 10000
                        , Item "DOC" (x.label ++ " + " ++ y.label ++ " named together") "documents naming both" (docsHref { emptyFilters | org = idOf ents "org" x.href, org2 = idOf ents "org" y.href, sort = "date-asc" }) 9000
                        ]

                    Nothing ->
                        []

            else if List.member verb [ "graph", "g" ] && rest /= "" then
                best 6 (orgItems ents rest) |> List.map (\o -> { o | kind = "CMD", label = "Graph filtered to " ++ o.label, href = "/graph/?org=" ++ idOf ents "org" o.href })

            else if List.member verb [ "m", "month" ] && String.length rest >= 7 then
                [ Item "QRY" ("Documents in " ++ Ui.prettyDate rest) "" (monthDocsHref emptyFilters (String.left 7 rest)) 10000 ]

            else if List.member verb [ "f", "findings" ] && rest /= "" then
                [ Item "CMD" ("Findings matching \"" ++ rest ++ "\"") "" ("/findings/?q=" ++ rest) 10000 ]

            else
                (pageItems raw ++ personItems ents raw ++ orgItems ents raw ++ docItems docs raw)
                    |> best 11
                    |> (\l ->
                            -- when nothing matches as a substring, Enter must not
                            -- jump to a scattered-letter match: search first
                            if String.length raw >= 2 && not (List.any strong (List.take 1 l)) then
                                searchItem raw :: List.filter strong l ++ List.filter (not << strong) l

                            else if String.length raw >= 3 then
                                l ++ [ withScore 0 (searchItem raw) ]

                            else
                                l
                       )

        _ ->
            []


keyDecoder : D.Decoder ( Msg, Bool )
keyDecoder =
    D.field "key" D.string
        |> D.andThen
            (\k ->
                -- Tab is left alone so focus moves on to the nav and the page
                if List.member k [ "ArrowUp", "ArrowDown", "Enter", "Escape" ] then
                    D.succeed ( CmdKey k, True )

                else
                    D.fail "other"
            )


view : Model -> Html Msg
view model =
    let
        items =
            if model.cmdOpen then
                suggestions model

            else
                []

        sel =
            clamp 0 (Basics.max 0 (List.length items - 1)) model.cmdSel
    in
    div [ class "cmd" ]
        [ span [ class "cmd-prompt" ] [ text ">" ]
        , input
            [ id "cmd"
            , type_ "text"
            , autocomplete False
            , spellcheck False
            , placeholder
                (if model.mobile then
                    "People, orgs, docs…"

                 else
                    "Jump to person, org, doc… or a command: p zakem · org gdi · q trusted partner · between zakem rogers   [/]"
                )
            , attribute "inputmode" "search"
            , attribute "enterkeyhint" "go"
            , attribute "autocapitalize" "none"
            , attribute "autocorrect" "off"
            , value model.cmdText
            , onInput CmdInput
            , onFocus (CmdFocus True)
            , onBlur (CmdFocus False)
            , preventDefaultOn "keydown" keyDecoder
            , attribute "aria-label" "Command bar"
            ]
            []
        , if model.cmdOpen && not (List.isEmpty items) then
            ul [ class "cmd-menu", attribute "role" "listbox" ]
                (List.indexedMap
                    (\i it ->
                        li
                            [ classList [ ( "sel", i == sel ) ]
                            , preventDefaultOn "mousedown" (D.succeed ( CmdPick it.href, True ))
                            ]
                            [ span [ class ("ck ck-" ++ String.toLower it.kind) ] [ text it.kind ]
                            , span [ class "cl" ] [ text it.label ]
                            , span [ class "cs" ] [ text it.sub ]
                            ]
                    )
                    items
                    ++ [ li [ class "cmd-foot" ]
                            [ text
                                (if model.mobile then
                                    "verbs: p o d q between net graph m f"

                                 else
                                    "↑↓ select · ⏎ open · esc close · tab leaves · verbs: p o d q between net graph m f"
                                )
                            ]
                       ]
                )

          else
            text ""
        ]
