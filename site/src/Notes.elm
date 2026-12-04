module Notes exposing
    ( Funder
    , Note
    , decoder
    , emptyFunder
    , emptyNote
    , encode
    , kinds
    , merge
    , orgKey
    , personKey
    )

{-| Your own research notes and the funding links you record for a person
or org. They're kept in localStorage and can be exported or imported as JSON.

Keys are "org:<org id>" or "person:<display name>". People are keyed by name
because person ids can change when the data is rebuilt.

-}

import Dict exposing (Dict)
import Json.Decode as D
import Json.Encode as E


type alias Funder =
    { name : String
    , kind : String
    , amount : String
    , source : String
    }


type alias Note =
    { text : String
    , funders : List Funder
    }


emptyNote : Note
emptyNote =
    Note "" []


emptyFunder : Funder
emptyFunder =
    Funder "" "Federal grant/contract" "" ""


kinds : List String
kinds =
    [ "Federal grant/contract"
    , "Foundation grant"
    , "Corporate"
    , "Individual donor"
    , "Dark money (501c4 / LLC / DAF / fiscal sponsor)"
    , "Foreign government"
    , "PAC / political"
    , "Employer / salary"
    , "Unknown"
    ]


orgKey : String -> String
orgKey id =
    "org:" ++ id


personKey : String -> String
personKey name =
    "person:" ++ name


withDefault : a -> D.Decoder a -> D.Decoder a
withDefault d dec =
    D.oneOf [ dec, D.succeed d ]


funderDecoder : D.Decoder Funder
funderDecoder =
    D.map4 Funder
        (withDefault "" (D.field "name" D.string))
        (withDefault "Unknown" (D.field "kind" D.string))
        (withDefault "" (D.field "amount" D.string))
        (withDefault "" (D.field "source" D.string))


noteDecoder : D.Decoder Note
noteDecoder =
    D.map2 Note
        (withDefault "" (D.field "text" D.string))
        (withDefault [] (D.field "funders" (D.list funderDecoder)))


decoder : D.Decoder (Dict String Note)
decoder =
    D.dict noteDecoder


encode : Dict String Note -> E.Value
encode =
    E.dict identity
        (\n ->
            E.object
                [ ( "text", E.string n.text )
                , ( "funders"
                  , E.list
                        (\f ->
                            E.object
                                [ ( "name", E.string f.name )
                                , ( "kind", E.string f.kind )
                                , ( "amount", E.string f.amount )
                                , ( "source", E.string f.source )
                                ]
                        )
                        n.funders
                  )
                ]
        )


{-| Merge imported notes into existing ones. Text is appended when both sides
have different text; funders are unioned.
-}
merge : Dict String Note -> Dict String Note -> Dict String Note
merge incoming existing =
    Dict.foldl
        (\k inc acc ->
            Dict.update k
                (\m ->
                    case m of
                        Nothing ->
                            Just inc

                        Just ex ->
                            Just
                                { text =
                                    if ex.text == inc.text || inc.text == "" then
                                        ex.text

                                    else if ex.text == "" then
                                        inc.text

                                    else
                                        ex.text ++ "\n\n" ++ inc.text
                                , funders = ex.funders ++ List.filter (\f -> not (List.member f ex.funders)) inc.funders
                                }
                )
                acc
        )
        existing
        incoming
