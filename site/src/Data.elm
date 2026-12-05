module Data exposing
    ( Contexts
    , Described
    , Doc
    , Edge
    , Entities
    , Org
    , Person
    , Slugs
    , emptySlugs
    , slugsDecoder
    , allDocs
    , categoryLabel
    , contextsDecoder
    , docsDecoder
    , entitiesDecoder
    , orgOf
    , primaryOrg
    , textsDecoder
    )

{-| Types and decoders for the JSON produced by scripts/build\_data.py.
-}

import Dict exposing (Dict)
import Json.Decode as D


type alias Doc =
    { id : String
    , batch : Int
    , title : String
    , type_ : String
    , sourceUrl : String
    , pages : Int
    , words : Int
    , method : String
    , people : List String
    , from : List String
    , to : List String
    , orgs : List String
    , date : String
    , dateLast : String
    , toAddrs : List String
    }


{-| A title or description quoted from the documents, how many times it
appears, and the first document it was seen in.
-}
type alias Described =
    { text : String
    , count : Int
    , doc : String
    }


{-| "p:<person id>" or "o:<org id>" -> doc id -> snippets with the match
wrapped in [[ ]].
-}
type alias Contexts =
    Dict String (Dict String (List String))


type alias Person =
    { id : String
    , name : String
    , orgs : List String
    , headerDocs : List String
    , mentionDocs : List String
    , sent : List String
    , received : List String
    , roles : List Described
    }


type alias Org =
    { id : String
    , name : String
    , category : String
    , domains : List String
    , docs : List String
    , people : List String
    , descriptions : List Described
    }


type alias Edge =
    { a : String
    , b : String
    , docs : List String
    }


{-| Person id / org id -> slug of its pre-rendered page (data/slugs.json,
written by scripts/page_index.py).
-}
type alias Slugs =
    { people : Dict String String
    , orgs : Dict String String
    }


emptySlugs : Slugs
emptySlugs =
    { people = Dict.empty, orgs = Dict.empty }


slugsDecoder : D.Decoder Slugs
slugsDecoder =
    D.map2 Slugs
        (D.field "people" (D.dict D.string))
        (D.field "orgs" (D.dict D.string))


type alias Entities =
    { slugs : Slugs
    , people : Dict String Person
    , orgs : Dict String Org
    , edges : List Edge
    , neighbors : Dict String (List ( String, List String ))
    , orgPairs : Dict ( String, String ) (List Edge)
    }


andMap : D.Decoder a -> D.Decoder (a -> b) -> D.Decoder b
andMap =
    D.map2 (|>)


docDecoder : D.Decoder Doc
docDecoder =
    D.succeed Doc
        |> andMap (D.field "id" D.string)
        |> andMap (D.field "batch" D.int)
        |> andMap (D.field "title" D.string)
        |> andMap (D.field "type" D.string)
        |> andMap (D.field "sourceUrl" D.string)
        |> andMap (D.field "pages" D.int)
        |> andMap (D.field "words" D.int)
        |> andMap (D.field "method" D.string)
        |> andMap (D.field "people" (D.list D.string))
        |> andMap (D.field "from" (D.list D.string))
        |> andMap (D.field "to" (D.list D.string))
        |> andMap (D.field "orgs" (D.list D.string))
        |> andMap (D.field "date" D.string)
        |> andMap (D.oneOf [ D.field "dateLast" D.string, D.succeed "" ])
        |> andMap (D.oneOf [ D.field "toAddrs" (D.list D.string), D.succeed [] ])


docsDecoder : D.Decoder (List Doc)
docsDecoder =
    D.list docDecoder


textsDecoder : D.Decoder (Dict String String)
textsDecoder =
    D.dict D.string


describedDecoder : String -> D.Decoder Described
describedDecoder textField =
    D.map3 Described
        (D.field textField D.string)
        (D.field "count" D.int)
        (D.field "doc" D.string)


contextsDecoder : D.Decoder Contexts
contextsDecoder =
    D.dict (D.dict (D.list D.string))


personDecoder : D.Decoder Person
personDecoder =
    D.succeed Person
        |> andMap (D.field "id" D.string)
        |> andMap (D.field "name" D.string)
        |> andMap (D.field "orgs" (D.list D.string))
        |> andMap (D.field "headerDocs" (D.list D.string))
        |> andMap (D.field "mentionDocs" (D.list D.string))
        |> andMap (D.field "sent" (D.list D.string))
        |> andMap (D.field "received" (D.list D.string))
        |> andMap (D.field "roles" (D.list (describedDecoder "title")))


orgDecoder : D.Decoder Org
orgDecoder =
    D.map7 Org
        (D.field "id" D.string)
        (D.field "name" D.string)
        (D.field "category" D.string)
        (D.field "domains" (D.list D.string))
        (D.field "docs" (D.list D.string))
        (D.field "people" (D.list D.string))
        (D.field "descriptions" (D.list (describedDecoder "text")))


edgeDecoder : D.Decoder Edge
edgeDecoder =
    D.map3 Edge
        (D.field "a" D.string)
        (D.field "b" D.string)
        (D.field "docs" (D.list D.string))


entitiesDecoder : D.Decoder Entities
entitiesDecoder =
    D.map3 build
        (D.field "people" (D.list personDecoder))
        (D.field "orgs" (D.list orgDecoder))
        (D.field "edges" (D.list edgeDecoder))


build : List Person -> List Org -> List Edge -> Entities
build people orgs edges =
    let
        peopleDict =
            Dict.fromList (List.map (\p -> ( p.id, p )) people)

        push k v =
            Dict.update k (\m -> Just (v :: Maybe.withDefault [] m))

        neighbors =
            List.foldl (\e acc -> acc |> push e.a ( e.b, e.docs ) |> push e.b ( e.a, e.docs )) Dict.empty edges

        pairKey e =
            case ( Maybe.andThen primaryOrg (Dict.get e.a peopleDict), Maybe.andThen primaryOrg (Dict.get e.b peopleDict) ) of
                ( Just oa, Just ob ) ->
                    if oa == ob then
                        Nothing

                    else
                        Just ( min oa ob, max oa ob )

                _ ->
                    Nothing

        orgPairs =
            List.foldl
                (\e acc ->
                    case pairKey e of
                        Just k ->
                            push k e acc

                        Nothing ->
                            acc
                )
                Dict.empty
                edges
    in
    { slugs = emptySlugs
    , people = peopleDict
    , orgs = Dict.fromList (List.map (\o -> ( o.id, o )) orgs)
    , edges = edges
    , neighbors = neighbors
    , orgPairs = orgPairs
    }


allDocs : Person -> List String
allDocs p =
    p.headerDocs ++ p.mentionDocs


primaryOrg : Person -> Maybe String
primaryOrg p =
    List.head p.orgs


orgOf : Entities -> Person -> Maybe Org
orgOf ents p =
    primaryOrg p |> Maybe.andThen (\o -> Dict.get o ents.orgs)


categoryLabel : String -> String
categoryLabel c =
    case c of
        "usg" ->
            "U.S. government"

        "foreign-gov" ->
            "Foreign government"

        "big-tech" ->
            "Tech platform"

        "ngo" ->
            "NGO / think tank"

        "contractor" ->
            "Contractor / firm"

        "academic" ->
            "Academic"

        "multilateral" ->
            "Multilateral"

        "media" ->
            "Media"

        "philanthropy" ->
            "Philanthropy"

        _ ->
            "Other"
