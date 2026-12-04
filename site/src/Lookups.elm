module Lookups exposing (Link, orgLinks, personLinks, searchName)

{-| Outbound links to public money / influence databases.

Nothing is fetched automatically: these are plain links the user clicks,
so no names leave the browser unless you follow one.

-}

import Url exposing (percentEncode)


type alias Link =
    { label : String
    , url : String
    , what : String
    }


{-| "Meta / Facebook" -> "Meta", "NORC at Univ. of Chicago" stays,
"Global Engagement Center (State)" -> "Global Engagement Center".
-}
searchName : String -> String
searchName name =
    name
        |> String.split " / "
        |> List.head
        |> Maybe.withDefault name
        |> String.split " ("
        |> List.head
        |> Maybe.withDefault name
        |> String.trim


orgLinks : String -> List Link
orgLinks rawName =
    let
        n =
            percentEncode (searchName rawName)
    in
    [ Link "USAspending.gov" ("https://www.usaspending.gov/search/?query=" ++ n) "Federal grants & contracts received, including USAID awards"
    , Link "ProPublica Nonprofit Explorer" ("https://projects.propublica.org/nonprofits/search?q=" ++ n) "IRS Form 990s: revenue, exec pay, grants given and received"
    , Link "OpenSecrets" ("https://www.opensecrets.org/search?q=" ++ n ++ "&type=orgs") "Lobbying spend, PAC money, employee political giving"
    , Link "FEC: donations by employees" ("https://www.fec.gov/data/receipts/individual-contributions/?contributor_employer=" ++ n) "Itemized political contributions listing this employer"
    , Link "FEC: committees" ("https://www.fec.gov/data/committees/?q=" ++ n) "PACs / committees tied to the org"
    , Link "LittleSis" ("https://littlesis.org/search?q=" ++ n) "Board interlocks, donors, relationships (run by Public Accountability Initiative, left-leaning)"
    , Link "InfluenceWatch" ("https://www.influencewatch.org/?s=" ++ n) "Funding profiles of nonprofits (run by Capital Research Center, right-leaning)"
    , Link "ICIJ Offshore Leaks" ("https://offshoreleaks.icij.org/search?q=" ++ n) "Offshore entities and shell companies (Panama/Pandora Papers, etc.)"
    , Link "OpenCorporates" ("https://opencorporates.com/companies?q=" ++ n) "Corporate registrations, officers, parent companies"
    , Link "SEC EDGAR full-text" ("https://www.sec.gov/edgar/search/#/q=%22" ++ n ++ "%22") "Public-company filings: board, ownership, related parties"
    , Link "Wikipedia" ("https://en.wikipedia.org/w/index.php?search=" ++ n) "Background"
    ]


personLinks : String -> Maybe String -> List Link
personLinks name orgName =
    let
        n =
            percentEncode name

        withOrg =
            case orgName of
                Just o ->
                    percentEncode ("\"" ++ name ++ "\" " ++ searchName o)

                Nothing ->
                    percentEncode ("\"" ++ name ++ "\"")
    in
    [ Link "FEC contributions" ("https://www.fec.gov/data/receipts/individual-contributions/?contributor_name=" ++ n) "Federal political donations made by this name"
    , Link "OpenSecrets donor lookup" ("https://www.opensecrets.org/donor-lookup/results?name=" ++ n) "Same FEC data, easier to read"
    , Link "LittleSis" ("https://littlesis.org/search?q=" ++ n) "Known board seats, employers, relationships"
    , Link "Web search" ("https://duckduckgo.com/?q=" ++ withOrg) "Name + org"
    , Link "LinkedIn" ("https://www.linkedin.com/search/results/people/?keywords=" ++ n) "Career history (may require login)"
    , Link "Wikipedia" ("https://en.wikipedia.org/w/index.php?search=" ++ n) "If notable"
    ]
