module PageData exposing
    ( IndexEntry
    , IndexMeta
    , Meta
    , NotFoundMeta
    , OrgMeta
    , Pages
    , PersonMeta
    , contexts
    , docText
    , explorer
    , head
    , metaDecoder
    , pages
    )

{-| Build-time data for the pre-rendered routes.

  - `pages`: site/gen/pages.json from scripts/page_index.py. Which pages
    exist (slugs), and each page's title, description, canonical URL and
    JSON-LD.
  - `explorer`: the explorer fully loaded from site/public/data/*.json, the
    same Model the browser builds (Snapshot cuts it down per page).
  - `docText`, `contexts`: one document's text, one entity's snippets, read
    by custom-backend-task.ts so a page never decodes the 7 MB texts.json.

-}

import Analysis
import BackendTask exposing (BackendTask)
import BackendTask.Custom
import BackendTask.File
import Data
import Dict exposing (Dict)
import Enriched
import FatalError exposing (FatalError)
import Head
import Json.Decode as D
import Json.Encode as E
import Snapshot
import Types


type alias Meta =
    { path : String
    , title : String
    , description : String
    , canonical : String
    , ogType : String
    , ld : String
    , robots : String
    }


type alias PersonMeta =
    { meta : Meta, slug : String, name : String, pid : Maybe String }


type alias OrgMeta =
    { meta : Meta, slug : String, oid : String, name : String }


type alias IndexEntry =
    { name : String, slug : String, blurb : String }


type alias IndexMeta =
    { meta : Meta
    , docCount : Int
    , pageCount : Int
    , wordCount : Int
    , docOrder : List String
    , people : List IndexEntry
    , orgs : List IndexEntry
    }


type alias NotFoundMeta =
    { title : String, description : String }


type alias Pages =
    { docs : List ( String, Meta )
    , people : List PersonMeta
    , orgs : List OrgMeta
    , index : IndexMeta
    , notFound : NotFoundMeta
    }


metaDecoder : D.Decoder Meta
metaDecoder =
    D.map7 Meta
        (D.field "path" D.string)
        (D.field "title" D.string)
        (D.field "description" D.string)
        (D.field "canonical" D.string)
        (D.field "ogType" D.string)
        (D.field "ld" D.value |> D.map (E.encode 0))
        (D.oneOf [ D.field "robots" D.string, D.succeed "index,follow" ])


entryDecoder : D.Decoder IndexEntry
entryDecoder =
    D.map3 IndexEntry
        (D.field "name" D.string)
        (D.field "slug" D.string)
        (D.field "blurb" D.string)


pagesDecoder : D.Decoder Pages
pagesDecoder =
    D.map5 Pages
        (D.field "docs" (D.list (D.map2 Tuple.pair (D.field "id" D.string) metaDecoder)))
        (D.field "people"
            (D.list
                (D.map4 PersonMeta
                    metaDecoder
                    (D.field "slug" D.string)
                    (D.field "name" D.string)
                    (D.field "pid" (D.nullable D.string))
                )
            )
        )
        (D.field "orgs"
            (D.list
                (D.map4 OrgMeta
                    metaDecoder
                    (D.field "slug" D.string)
                    (D.field "oid" D.string)
                    (D.field "name" D.string)
                )
            )
        )
        (D.field "index"
            (D.map7 IndexMeta
                metaDecoder
                (D.field "docCount" D.int)
                (D.field "pageCount" D.int)
                (D.field "wordCount" D.int)
                (D.field "docOrder" (D.list D.string))
                (D.field "people" (D.list entryDecoder))
                (D.field "orgs" (D.list entryDecoder))
            )
        )
        (D.field "notFound"
            (D.map2 NotFoundMeta (D.field "title" D.string) (D.field "description" D.string))
        )


pages : BackendTask FatalError Pages
pages =
    BackendTask.File.jsonFile pagesDecoder "gen/pages.json"
        |> BackendTask.allowFatal


json : String -> D.Decoder a -> BackendTask FatalError a
json file decoder =
    BackendTask.File.jsonFile decoder ("public/data/" ++ file)
        |> BackendTask.allowFatal


{-| The explorer with every data file loaded, as in the browser.
-}
explorer : BackendTask FatalError Types.Model
explorer =
    BackendTask.map7
        (\docs ents slugs orgs people findings analysis ->
            Snapshot.loaded
                { docs = docs
                , ents = ents
                , slugs = slugs
                , orgs = orgs
                , people = people
                , findings = findings
                , analysis = analysis
                }
        )
        (json "docs.json" Data.docsDecoder)
        (json "entities.json" Data.entitiesDecoder)
        (json "slugs.json" Data.slugsDecoder)
        (json "enriched/orgs.json" Enriched.orgsDecoder)
        (json "enriched/people.json" Enriched.peopleDecoder)
        (json "enriched/findings.json" Enriched.findingsDecoder)
        (json "analysis.json" Analysis.decoder)


docText : String -> BackendTask FatalError String
docText id =
    BackendTask.Custom.run "docText" (E.string id) D.string
        |> BackendTask.allowFatal


{-| Snippets for "p:<id>" or "o:<id>", keyed by document id.
-}
contexts : String -> BackendTask FatalError Data.Contexts
contexts key =
    BackendTask.Custom.run "contexts" (E.string key) (D.dict (D.list D.string))
        |> BackendTask.allowFatal
        |> BackendTask.map (Dict.singleton key)


{-| The head tags the old Python pages had: description, canonical, robots,
Open Graph, Twitter card and JSON-LD. (The title comes from the view; the
GA tag, theme colour and stylesheet from elm-pages.config.mjs.) A noindex
page (404.html) gets only its description and robots.
-}
head : Meta -> List Head.Tag
head m =
    if String.startsWith "noindex" m.robots then
        [ Head.metaName "description" (Head.raw m.description)
        , Head.metaName "robots" (Head.raw m.robots)
        , Head.metaProperty "og:image" (Head.raw "https://usaidfiles.net/og-image.png")
        ]

    else
        indexable m


indexable : Meta -> List Head.Tag
indexable m =
    let
        image =
            "https://usaidfiles.net/og-image.png"

        name n v =
            Head.metaName n (Head.raw v)

        prop n v =
            Head.metaProperty n (Head.raw v)
    in
    [ name "description" m.description
    , Head.nonLoadingNode "link" [ ( "rel", Head.raw "canonical" ), ( "href", Head.raw m.canonical ) ]
    , name "robots" m.robots
    , prop "og:type" m.ogType
    , prop "og:site_name" "USAID Files Explorer"
    , prop "og:title" m.title
    , prop "og:description" m.description
    , prop "og:url" m.canonical
    , prop "og:image" image
    , prop "og:image:type" "image/png"
    , prop "og:image:width" "1200"
    , prop "og:image:height" "630"
    , prop "og:image:alt" m.title
    , name "twitter:card" "summary_large_image"
    , name "twitter:title" m.title
    , name "twitter:description" m.description
    , name "twitter:image" image
    , name "twitter:image:alt" m.title
    ]
        ++ (case D.decodeString D.value m.ld of
                Ok v ->
                    [ Head.structuredData v ]

                Err _ ->
                    []
           )
