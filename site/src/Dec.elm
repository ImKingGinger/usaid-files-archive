module Dec exposing (anyText, bool, float, int, list, maybeFloat, opt, optList, optStr, srcText, year)

{-| Lenient decoders for files that other tools are still writing: missing
fields, nulls, numbers-as-strings and odd shapes all degrade to defaults
instead of failing the whole file.
-}

import Json.Decode as D exposing (Decoder)


{-| Optional field with a default (also used when null or the wrong shape).
-}
opt : String -> Decoder a -> a -> Decoder a
opt name dec default =
    D.oneOf [ D.field name (D.oneOf [ D.null default, dec ]), D.succeed default ]


optStr : String -> Decoder String
optStr name =
    opt name anyText ""


optList : String -> Decoder a -> Decoder (List a)
optList name dec =
    opt name (list dec) []


{-| A list that skips items it can't decode.
-}
list : Decoder a -> Decoder (List a)
list dec =
    D.oneOf
        [ D.list (D.oneOf [ D.map Just dec, D.succeed Nothing ]) |> D.map (List.filterMap identity)
        , D.succeed []
        ]


cleanNumber : String -> Maybe Float
cleanNumber s =
    let
        t =
            s |> String.replace "$" "" |> String.replace "," "" |> String.trim
    in
    String.toFloat t


maybeFloat : Decoder (Maybe Float)
maybeFloat =
    D.oneOf
        [ D.null Nothing
        , D.map Just D.float
        , D.string |> D.map cleanNumber
        , D.succeed Nothing
        ]


float : Decoder Float
float =
    maybeFloat |> D.map (Maybe.withDefault 0)


int : Decoder Int
int =
    D.oneOf
        [ D.int
        , D.float |> D.map round
        , D.list D.value |> D.map List.length
        , D.string |> D.map (cleanNumber >> Maybe.map round >> Maybe.withDefault 0)
        , D.succeed 0
        ]


bool : Decoder Bool
bool =
    D.oneOf [ D.bool, D.null False, D.string |> D.map (\s -> String.toLower s == "true" || s == "yes"), D.succeed False ]


{-| Strings, numbers, booleans, lists of those, or {label/url/name/title}
objects, flattened to display text.
-}
anyText : Decoder String
anyText =
    D.oneOf
        [ D.string
        , D.int |> D.map String.fromInt
        , D.float |> D.map String.fromFloat
        , D.bool
            |> D.map
                (\b ->
                    if b then
                        "yes"

                    else
                        "no"
                )
        , D.null ""
        , D.list (D.lazy (\_ -> anyText)) |> D.map (List.filter ((/=) "") >> String.join ", ")
        , D.map2
            (\t o ->
                if t /= "" && o /= "" then
                    t ++ " · " ++ o

                else
                    t ++ o
            )
            (D.oneOf [ D.field "title" D.string, D.field "role" D.string, D.succeed "" ])
            (D.oneOf [ D.field "org" D.string, D.field "name" D.string, D.field "label" D.string, D.field "url" D.string, D.succeed "" ])
        , D.succeed ""
        ]


{-| A source: a URL or label string, or an object with one.
-}
srcText : Decoder String
srcText =
    D.oneOf
        [ D.string
        , D.field "url" D.string
        , D.field "label" D.string
        , D.list D.string |> D.map (List.head >> Maybe.withDefault "")
        , D.succeed ""
        ]


{-| 2022, "2022", "FY2022", "2022-09-30" -> 2022.
-}
year : Decoder Int
year =
    D.oneOf
        [ D.int
        , D.float |> D.map round
        , D.string
            |> D.map
                (\s ->
                    s
                        |> String.toList
                        |> List.filter Char.isDigit
                        |> List.take 4
                        |> String.fromList
                        |> String.toInt
                        |> Maybe.withDefault 0
                )
        , D.succeed 0
        ]
