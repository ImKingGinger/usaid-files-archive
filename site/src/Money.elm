module Money exposing
    ( Split
    , agencyKey
    , counts
    , federal
    , federalCell
    , funderKey
    , funderKindLabel
    , isFederalFunder
    , notFunding
    , parentScoped
    , privateFunders
    , privateTotal
    , quiet
    , reportedFederal
    )

{-| One definition of "how much money" for every page.

Federal = USAspending prime awards: USAID, State, and Other federal (total
minus USAID minus State, or `federal_awards.other_total`). Orgs whose awards
are recorded on a parent (`federal_awards_scope: "parent"`) are left out of
totals and say "see parent".

Funding = funder rows that are grants or donations. Owners/parents,
endowments/founders and debt/investment are not funding and never summed.
Federal-agency funder rows, and rows flagged `counted_in_federal_awards`,
never stack on top of the awards.

-}

import Dict
import Enriched exposing (Funder, OrgE)


type alias Split =
    { usaid : Float, state : Float, other : Float, total : Float }


parentScoped : OrgE -> Bool
parentScoped e =
    String.toLower (String.trim e.awardsScope) == "parent"


agencyKey : String -> String
agencyKey a =
    let
        l =
            String.toLower a
    in
    if String.contains "usaid" l || String.contains "international development" l then
        "USAID"

    else if l == "state" || String.contains "department of state" l || String.contains "state dep" l || String.startsWith "state " l || String.contains "global engagement" l then
        "State Dept"

    else
        "Other federal"


{-| USAID / State / Other federal / total from the awards record, or Nothing
when there is none (or it belongs to the parent org).
-}
federal : OrgE -> Maybe Split
federal e =
    if parentScoped e then
        Nothing

    else
        case e.awards of
            Just aw ->
                let
                    byAg k =
                        aw.byYear |> List.filter (\y -> agencyKey y.agency == k) |> List.map .amount |> List.sum

                    us =
                        aw.usaid |> Maybe.withDefault (byAg "USAID")

                    st =
                        aw.state |> Maybe.withDefault (byAg "State Dept")

                    tot =
                        case aw.total of
                            Just t ->
                                t

                            Nothing ->
                                us + st + Maybe.withDefault (byAg "Other federal") aw.otherTotal

                    oth =
                        case aw.otherTotal of
                            Just o ->
                                o

                            Nothing ->
                                Basics.max 0 (tot - us - st)
                in
                if tot <= 0 && us <= 0 && st <= 0 then
                    Nothing

                else
                    Just { usaid = us, state = st, other = oth, total = Basics.max tot (us + st) }

            Nothing ->
                Nothing


{-| Table cell text for a federal figure: "see parent" for parent-scoped orgs.
-}
federalCell : (Float -> String) -> (Split -> Float) -> Maybe OrgE -> String
federalCell fmt pick me =
    case me of
        Just e ->
            if parentScoped e then
                "see parent"

            else
                case federal e of
                    Just s ->
                        if pick s > 0 then
                            fmt (pick s)

                        else
                            "—"

                    Nothing ->
                        ""

        Nothing ->
            ""


{-| Owner / parent, endowment / founder, debt / investment: not grants.
-}
notFunding : String -> Bool
notFunding kind =
    let
        l =
            String.toLower kind
    in
    String.startsWith "owner" l
        || String.startsWith "endowment" l
        || String.startsWith "debt" l
        || String.contains "not a grant" l
        || String.contains "acquisition" l


agencyNames : List String
agencyNames =
    [ "usaid", "agency for international development", "department of state", "state department", "state dept", "global engagement center", "u.s. department of", "united states department of", "national science foundation", "national institutes of health", "u.s. army", "u.s. air force", "u.s. navy", "office of the secretary" ]


isFederalFunder : Funder -> Bool
isFederalFunder fu =
    let
        l =
            String.toLower fu.name
    in
    fu.countedInFederal
        || String.contains "federal" (String.toLower fu.kind)
        || List.any (\n -> String.contains n l) agencyNames


{-| Short label for a funder kind.
-}
funderKindLabel : String -> String
funderKindLabel k =
    if k == "" then
        "Unknown"

    else
        k


{-| Group key: `funder_id` when given, else a normalised name.
-}
funderKey : Funder -> String
funderKey fu =
    if fu.funderId /= "" then
        "id:" ++ fu.funderId

    else
        fu.name
            |> String.toLower
            |> String.replace "the " ""
            |> String.replace ", inc." ""
            |> String.replace " inc." ""
            |> String.replace " foundation" ""
            |> String.replace "u.s. agency for international development (usaid)" "usaid"
            |> String.replace "u.s. agency for international development" "usaid"
            |> String.replace "united states agency for international development" "usaid"
            |> String.replace "u.s. department of state" "state department"
            |> String.replace "united states department of state" "state department"
            |> String.replace "u.s. state department" "state department"
            |> String.trim


{-| May this row be summed? `count_in_totals` when the file gives it;
otherwise derived: not an owner/endowment/debt row, not already inside the
federal awards.
-}
counts : Funder -> Bool
counts fu =
    case fu.countInTotals of
        Just b ->
            b

        Nothing ->
            not (notFunding fu.kind) && not fu.countedInFederal


{-| Funding rows for the left of the flow (grants, donations, foreign
governments, pass-through sub-awards…). Federal-kind rows only appear here
when the file flags them countable (money that is not in the prime awards);
otherwise they are either inside the awards or, for orgs with no awards
record, on the federal side as reported figures.
-}
privateFunders : OrgE -> List Funder
privateFunders e =
    let
        hasAwards =
            federal e /= Nothing || parentScoped e
    in
    e.funders
        |> List.filter
            (\fu ->
                counts fu
                    && (not (isFederalFunder fu)
                            || (fu.countInTotals == Just True && hasAwards)
                       )
            )


{-| Sum of private funding, one figure per funder (the largest reported) so
two sources quoting the same grant are not added together.
-}
privateTotal : OrgE -> Float
privateTotal e =
    privateFunders e
        |> List.filterMap (\fu -> fu.amount |> Maybe.map (\a -> ( funderKey fu, a )))
        |> List.foldl (\( k, a ) -> Dict.update k (\m -> Just (Basics.max a (Maybe.withDefault 0 m)))) Dict.empty
        |> Dict.values
        |> List.sum


{-| Federal money reported by funder rows, for orgs with no awards record:
agency bucket -> largest figure.
-}
reportedFederal : OrgE -> List ( String, Float )
reportedFederal e =
    e.funders
        |> List.filter (\fu -> isFederalFunder fu && counts fu)
        |> List.filterMap (\fu -> fu.amount |> Maybe.map (\v -> ( ( agencyKey fu.name, funderKey fu ), v )))
        |> List.foldl (\( k, v ) -> Dict.update k (\m -> Just (Basics.max v (Maybe.withDefault 0 m)))) Dict.empty
        |> Dict.toList
        |> List.foldl (\( ( ag, _ ), v ) -> Dict.update ag (\m -> Just (v + Maybe.withDefault 0 m))) Dict.empty
        |> Dict.toList


{-| Blank out "see parent" in the part columns; the total column says it.
-}
quiet : String -> String
quiet s =
    if s == "see parent" then
        ""

    else
        s
