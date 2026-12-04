module Enriched exposing
    ( Affil
    , Award
    , AwardYear
    , Awards
    , Evidence
    , Fin
    , Finding
    , Funder
    , Interlock
    , InterlockOrg
    , Leader
    , Link
    , Lobby
    , News
    , OrgE
    , OrgsFile
    , PersonE
    , Position
    , Rel
    , findingsDecoder
    , parseMoney
    , orgsDecoder
    , peopleDecoder
    , statusKey
    )

{-| Enrichment files written by research agents: public records about orgs
and people, and fact-checks of public claims about the archive. Every field
is optional.
-}

import Dec
import Dict exposing (Dict)
import Json.Decode as D exposing (Decoder)


type alias Link =
    { label : String, url : String }


type alias Leader =
    { name : String, role : String, source : String, board : Bool }


type alias Fin =
    { year : Int
    , revenue : Maybe Float
    , expenses : Maybe Float
    , assets : Maybe Float
    , govGrants : Maybe Float
    , source : String
    , entity : String
    }


type alias AwardYear =
    { year : Int, agency : String, amount : Float }


type alias Award =
    { id : String
    , agency : String
    , amount : Float
    , start : String
    , end : String
    , description : String
    , url : String
    }


type alias Awards =
    { total : Maybe Float
    , usaid : Maybe Float
    , state : Maybe Float
    , byYear : List AwardYear
    , top : List Award
    , recipientMatch : String
    , source : String
    , otherTotal : Maybe Float
    }


{-| `amount` is `amount_usd` when the research agents give one, else the
first dollar figure found in `amountText` (prose like "$5,833,000 across 15
grants"). `funderId` groups the same funder across orgs; `countedInFederal`
marks rows already inside the USAspending award totals.
-}
type alias Funder =
    { name : String
    , kind : String
    , amount : Maybe Float
    , amountText : String
    , years : String
    , source : String
    , amountUsd : Maybe Float
    , amountBasis : String
    , funderId : String
    , countedInFederal : Bool
    , countInTotals : Maybe Bool
    , amountMin : Maybe Float
    , reportedUsd : Maybe Float
    , amountNote : String
    , kindNote : String
    , merged : Int
    }


type alias InterlockOrg =
    { id : String, role : String, source : String, board : Bool }


{-| One person who sits on the board or leadership of several orgs.
-}
type alias Interlock =
    { name : String, matchBasis : String, orgs : List InterlockOrg }


type alias OrgsFile =
    { orgs : Dict String OrgE, interlocks : List Interlock }


type alias Lobby =
    { year : Int, amount : Maybe Float, source : String }


type alias Rel =
    { name : String, type_ : String, detail : String, source : String }


type alias News =
    { date : String, title : String, outlet : String, url : String }


type alias OrgE =
    { summary : String
    , website : String
    , type_ : String
    , hq : String
    , founded : String
    , ein : String
    , leaders : List Leader
    , financials : List Fin
    , awards : Maybe Awards
    , funders : List Funder
    , lobbying : List Lobby
    , relationships : List Rel
    , news : List News
    , sources : List Link
    , confidence : String
    , awardsScope : String
    , parentOrg : String
    , parentName : String
    }


type alias Position =
    { org : String, title : String, start : String, end : String, source : String }


type alias Affil =
    { org : String, type_ : String, source : String }


type alias PersonE =
    { summary : String
    , publicFigure : Bool
    , current : String
    , positions : List Position
    , affiliations : List Affil
    , links : List Link
    , sources : List Link
    , confidence : String
    }


type alias Evidence =
    { doc : String, quote : String }


type alias Finding =
    { id : String
    , claim : String
    , who : String
    , date : String
    , url : String
    , topic : String
    , kind : String
    , status : String
    , analysis : String
    , evidence : List Evidence
    , people : List String
    , orgs : List String
    }


andMap : Decoder a -> Decoder (a -> b) -> Decoder b
andMap =
    D.map2 (|>)


src : Decoder String
src =
    Dec.opt "source" Dec.srcText ""


link : Decoder Link
link =
    D.oneOf
        [ D.map2 Link (Dec.optStr "label") (Dec.opt "url" Dec.srcText "")
            |> D.map
                (\l ->
                    if l.label == "" then
                        { l | label = l.url }

                    else
                        l
                )
        , D.string |> D.map (\s -> Link s s)
        ]


leader : Decoder Leader
leader =
    D.map4 Leader (Dec.optStr "name") (Dec.optStr "role") src (Dec.opt "board" Dec.bool False)


fin : Decoder Fin
fin =
    D.map7 Fin
        (Dec.opt "year" Dec.year 0)
        (Dec.opt "revenue" Dec.maybeFloat Nothing)
        (Dec.opt "expenses" Dec.maybeFloat Nothing)
        (Dec.opt "assets" Dec.maybeFloat Nothing)
        (Dec.opt "gov_grants" Dec.maybeFloat Nothing)
        src
        (Dec.opt "entity"
            (D.oneOf
                [ D.string
                , D.map2
                    (\n e ->
                        if e /= "" && n /= "" then
                            n ++ " · EIN " ++ e

                        else
                            n ++ e
                    )
                    (Dec.optStr "name")
                    (Dec.optStr "ein")
                ]
            )
            ""
        )


awards : Decoder Awards
awards =
    D.map8 Awards
        (Dec.opt "total" Dec.maybeFloat Nothing)
        (Dec.opt "usaid_total" Dec.maybeFloat Nothing)
        (Dec.opt "state_total" Dec.maybeFloat Nothing)
        (Dec.optList "by_year" (D.map3 AwardYear (Dec.opt "year" Dec.year 0) (Dec.optStr "agency") (Dec.opt "amount" Dec.float 0)))
        (Dec.optList "top"
            (D.map7 Award
                (Dec.optStr "id")
                (Dec.optStr "agency")
                (Dec.opt "amount" Dec.float 0)
                (Dec.optStr "start")
                (Dec.optStr "end")
                (Dec.optStr "description")
                (Dec.opt "url" Dec.srcText "")
            )
        )
        (Dec.optStr "recipient_match")
        src
        (Dec.opt "other_total" Dec.maybeFloat Nothing)


funder : Decoder Funder
funder =
    D.succeed
        (\n k t y s usd basis fid counted cit amin rep note knote mrg ->
            { name = n
            , kind = k
            , amount =
                case ( usd, cit ) of
                    ( Just v, _ ) ->
                        Just v

                    -- curated rows: no amount_usd means no usable dollar figure
                    ( Nothing, Just _ ) ->
                        Nothing

                    ( Nothing, Nothing ) ->
                        parseMoney t
            , amountText = t
            , years = y
            , source = s
            , amountUsd = usd
            , amountBasis = basis
            , funderId = fid
            , countedInFederal = counted
            , countInTotals = cit
            , amountMin = amin
            , reportedUsd = rep
            , amountNote = note
            , kindNote = knote
            , merged = mrg
            }
        )
        |> andMap (Dec.optStr "name")
        |> andMap (Dec.optStr "kind")
        |> andMap (Dec.opt "amount" Dec.anyText "")
        |> andMap (Dec.optStr "years")
        |> andMap src
        |> andMap (Dec.opt "amount_usd" Dec.maybeFloat Nothing)
        |> andMap (Dec.optStr "amount_basis")
        |> andMap (Dec.optStr "funder_id")
        |> andMap (Dec.opt "counted_in_federal_awards" Dec.bool False)
        |> andMap (Dec.opt "count_in_totals" (D.map Just Dec.bool) Nothing)
        |> andMap (Dec.opt "amount_usd_min" Dec.maybeFloat Nothing)
        |> andMap (Dec.opt "reported_amount_usd" Dec.maybeFloat Nothing)
        |> andMap (Dec.optStr "amount_note")
        |> andMap (Dec.optStr "kind_note")
        |> andMap (Dec.opt "merged" (D.list D.value |> D.map List.length) 0)


{-| First US-dollar amount in free text: "$472.6M since 2008", "3 grants
totaling $985,126", "$1.5 million", "5,000 usd", "about $5.5 million".
Percentages and other currencies give Nothing.
-}
parseMoney : String -> Maybe Float
parseMoney raw =
    let
        t =
            String.toLower raw

        numberAt s =
            let
                digits =
                    s |> String.toList |> takeWhile (\c -> Char.isDigit c || c == ',' || c == '.')

                numStr =
                    digits |> String.fromList |> String.replace "," "" |> stripDot

                after =
                    String.dropLeft (List.length digits) s |> String.trimLeft

                mult =
                    if String.startsWith "billion" after || String.startsWith "bn" after || String.startsWith "b " after || after == "b" || String.startsWith "b)" after || String.startsWith "b;" after || String.startsWith "b," after then
                        1.0e9

                    else if String.startsWith "million" after || String.startsWith "m " after || after == "m" || String.startsWith "m)" after || String.startsWith "m;" after || String.startsWith "m," after || String.startsWith "mn" after then
                        1.0e6

                    else if String.startsWith "thousand" after || String.startsWith "k " after || after == "k" || String.startsWith "k)" after then
                        1.0e3

                    else
                        1
            in
            if List.isEmpty digits then
                Nothing

            else
                String.toFloat numStr |> Maybe.map (\v -> v * mult)

        stripDot s =
            if String.endsWith "." s then
                String.dropRight 1 s

            else
                s

        fromDollar =
            String.indexes "$" t
                |> List.filterMap (\i -> numberAt (String.dropLeft (i + 1) t |> String.trimLeft))
                |> List.head

        fromUsd =
            case String.indexes " usd" t of
                i :: _ ->
                    String.left i t |> String.words |> List.reverse |> List.head |> Maybe.andThen numberAt

                [] ->
                    Nothing
    in
    case String.toFloat (String.trim raw) of
        Just v ->
            Just v

        Nothing ->
            case fromDollar of
                Just v ->
                    Just v

                Nothing ->
                    fromUsd


takeWhile : (a -> Bool) -> List a -> List a
takeWhile ok xs =
    case xs of
        x :: rest ->
            if ok x then
                x :: takeWhile ok rest

            else
                []

        [] ->
            []


orgE : Decoder OrgE
orgE =
    D.succeed OrgE
        |> andMap (Dec.optStr "summary")
        |> andMap (Dec.opt "website" Dec.srcText "")
        |> andMap (Dec.optStr "type")
        |> andMap (Dec.optStr "hq")
        |> andMap (Dec.optStr "founded")
        |> andMap (Dec.optStr "ein")
        |> andMap (Dec.optList "leaders" leader)
        |> andMap (Dec.optList "financials" fin |> D.map (List.filter (\f -> f.year > 0) >> List.sortBy .year))
        |> andMap (Dec.opt "federal_awards" (D.map Just awards) Nothing)
        |> andMap (Dec.optList "funders" funder)
        |> andMap (Dec.optList "lobbying" (D.map3 Lobby (Dec.opt "year" Dec.year 0) (Dec.opt "amount" Dec.maybeFloat Nothing) src) |> D.map (List.sortBy .year))
        |> andMap (Dec.optList "relationships" (D.map4 Rel (Dec.optStr "name") (Dec.optStr "type") (Dec.optStr "detail") src))
        |> andMap (Dec.optList "news" (D.map4 News (Dec.optStr "date") (Dec.optStr "title") (Dec.optStr "outlet") (Dec.opt "url" Dec.srcText "")))
        |> andMap (Dec.optList "sources" link)
        |> andMap (Dec.optStr "confidence_notes")
        |> andMap (Dec.optStr "federal_awards_scope")
        |> andMap (Dec.optStr "parent_org")
        |> andMap (Dec.optStr "parent_name")


orgsDecoder : Decoder OrgsFile
orgsDecoder =
    D.map2 OrgsFile
        (Dec.opt "orgs" (lenientDict orgE) Dict.empty)
        (Dec.optList "interlocks"
            (D.map3 Interlock
                (Dec.optStr "name")
                (Dec.optStr "match_basis")
                (Dec.optList "orgs" (D.map4 InterlockOrg (Dec.optStr "id") (Dec.optStr "role") src (Dec.opt "board" Dec.bool False)))
            )
        )


lenientDict : Decoder a -> Decoder (Dict String a)
lenientDict dec =
    D.oneOf
        [ D.dict (D.oneOf [ D.map Just dec, D.succeed Nothing ]) |> D.map (Dict.foldl (\k v acc -> Maybe.map (\x -> Dict.insert k x acc) v |> Maybe.withDefault acc) Dict.empty)
        , D.succeed Dict.empty
        ]


personE : Decoder PersonE
personE =
    D.map8 PersonE
        (Dec.optStr "summary")
        (Dec.opt "public_figure" Dec.bool False)
        (Dec.optStr "current")
        (Dec.optList "positions" (D.map5 Position (Dec.optStr "org") (Dec.optStr "title") (Dec.optStr "start") (Dec.optStr "end") src))
        (Dec.optList "affiliations" (D.map3 Affil (Dec.optStr "org") (Dec.optStr "type") src))
        (Dec.optList "links" link)
        (Dec.optList "sources" link)
        (Dec.optStr "confidence_notes")


peopleDecoder : Decoder (Dict String PersonE)
peopleDecoder =
    Dec.opt "people" (lenientDict personE) Dict.empty


finding : Decoder Finding
finding =
    D.succeed Finding
        |> andMap (Dec.optStr "id")
        |> andMap (Dec.optStr "claim")
        |> andMap (Dec.optStr "who")
        |> andMap (Dec.optStr "date")
        |> andMap (Dec.opt "url" Dec.srcText "")
        |> andMap (Dec.optStr "topic")
        |> andMap (Dec.optStr "kind")
        |> andMap (Dec.optStr "status")
        |> andMap (Dec.optStr "our_analysis")
        |> andMap
            (Dec.optList "evidence"
                (D.oneOf
                    [ D.map2 Evidence (Dec.optStr "doc") (Dec.optStr "quote")
                    , D.string |> D.map (\s -> Evidence s "")
                    ]
                )
            )
        |> andMap (D.oneOf [ D.at [ "entities", "people" ] (Dec.list Dec.anyText), D.succeed [] ])
        |> andMap (D.oneOf [ D.at [ "entities", "orgs" ] (Dec.list Dec.anyText), D.succeed [] ])


findingsDecoder : Decoder (List Finding)
findingsDecoder =
    D.oneOf
        [ D.field "findings" (Dec.list finding)
        , Dec.list finding
        ]
        |> D.map (List.indexedMap (\i f -> if f.id == "" then { f | id = "F" ++ String.fromInt (i + 1) } else f))


{-| Normalised status: replicated | partial | not | unverifiable | extended | other
-}
statusKey : String -> String
statusKey s =
    let
        l =
            String.toLower s
    in
    if String.startsWith "replicat" l then
        "replicated"

    else if String.startsWith "partial" l then
        "partial"

    else if String.startsWith "not" l then
        "not"

    else if String.startsWith "unverif" l then
        "unverifiable"

    else if String.startsWith "extend" l then
        "extended"

    else
        "other"
