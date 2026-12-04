#!/usr/bin/env python3
"""Build the JSON data files the Elm explorer loads.

Reads usaid-files.jsonl and writes into site/public/data/:
  docs.json      document metadata + extracted people/orgs per doc
  texts.json     id -> full text (loaded lazily by the site)
  entities.json  people, orgs, person<->person edges, org co-mentions

Extraction is heuristic:
  * People come from email/chat headers (From/To/Cc, Google Vault sender lines,
    "Last, First EOP/NSC" style), then known full names are also matched in
    document bodies ("mentioned in").
  * Orgs come from email domains (mapped via ORG_DOMAINS) and from a curated
    keyword list (ORG_KEYWORDS) matched in document text.
  * Edges: two people are linked when they appear together in one message
    header block (sender -> recipients, or co-recipients). Weight = number of
    documents in which that happens.

Shared appearance in a header is not proof of a relationship; the site shows
the documents behind every edge so it can be checked.
"""
import collections
import datetime
import difflib
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SRC = ROOT / "usaid-files.jsonl"
OUT = ROOT / "site" / "public" / "data"

# Category values: usg, foreign-gov, big-tech, ngo, contractor, academic,
# multilateral, media, philanthropy, other
ORGS = {
    # id: (display name, category)
    "usaid": ("USAID", "usg"),
    "state": ("U.S. Department of State", "usg"),
    "gec": ("Global Engagement Center (State)", "usg"),
    "nsc": ("National Security Council (EOP)", "usg"),
    "ostp": ("Office of Science & Technology Policy (EOP)", "usg"),
    "eop": ("Executive Office of the President", "usg"),
    "hhs": ("Dept. of Health & Human Services", "usg"),
    "cdc": ("CDC", "usg"),
    "cisa": ("CISA (DHS)", "usg"),
    "dhs": ("Dept. of Homeland Security", "usg"),
    "dod": ("Department of Defense", "usg"),
    "census": ("U.S. Census Bureau", "usg"),
    # USAID's internal Information Resilience Council (2022-): "usg" is the UI's category for US-government bodies
    "irc": ("Information Resilience Council (USAID)", "usg"),
    "mcc": ("Millennium Challenge Corporation", "usg"),
    "fcdo": ("UK Foreign, Commonwealth & Development Office", "foreign-gov"),
    "meta": ("Meta / Facebook", "big-tech"),
    "google": ("Google", "big-tech"),
    "youtube": ("YouTube", "big-tech"),
    "jigsaw": ("Jigsaw (Google)", "big-tech"),
    "twitter": ("Twitter / X", "big-tech"),
    "microsoft": ("Microsoft", "big-tech"),
    "amazon": ("Amazon", "big-tech"),
    "ibm": ("IBM", "big-tech"),
    "uber": ("Uber", "big-tech"),
    "tiktok": ("TikTok", "big-tech"),
    "telegram": ("Telegram", "big-tech"),
    "whatsapp": ("WhatsApp", "big-tech"),
    "tip": ("Telecom Infra Project", "big-tech"),
    "internews": ("Internews", "ngo"),
    "freedomhouse": ("Freedom House", "ngo"),
    "fhi360": ("FHI 360", "ngo"),
    "ifes": ("IFES", "ngo"),
    "ndi": ("National Democratic Institute", "ngo"),
    "iri": ("International Republican Institute", "ngo"),
    "ned": ("National Endowment for Democracy", "ngo"),
    "irex": ("IREX", "ngo"),
    "gdi": ("Global Disinformation Index", "ngo"),
    "freetheslaves": ("Free the Slaves", "ngo"),
    "victoryfund": ("LGBTQ+ Victory Fund", "ngo"),
    "hackshackers": ("Hacks/Hackers (MisinfoCon)", "ngo"),
    "firstdraft": ("First Draft", "ngo"),
    "dfrlab": ("Atlantic Council DFRLab", "ngo"),
    "atlanticcouncil": ("Atlantic Council", "ngo"),
    "asd": ("Alliance for Securing Democracy (GMF)", "ngo"),
    "aspen": ("Aspen Institute", "ngo"),
    "rand": ("RAND Corporation", "ngo"),
    "ifcn": ("Poynter / IFCN", "ngo"),
    "newsguard": ("NewsGuard", "contractor"),
    "graphika": ("Graphika", "contractor"),
    "moonshot": ("Moonshot", "contractor"),
    "zinc": ("Zinc Network", "contractor"),
    "dai": ("DAI Global", "contractor"),
    "chemonics": ("Chemonics", "contractor"),
    "norc": ("NORC at Univ. of Chicago", "contractor"),
    "wwcglobal": ("WWC Global", "contractor"),
    "encompass": ("Encompass LLC", "contractor"),
    "lovefrankie": ("Love Frankie", "contractor"),
    "reingold": ("Reingold", "contractor"),
    "clcomm": ("CL Communications", "contractor"),
    "banyan": ("Banyan Global", "contractor"),
    "integra": ("Integra LLC", "contractor"),
    "pearlconsult": ("Pearl Consult", "contractor"),
    "centam": ("CentAm Partnership", "contractor"),
    "ncta": ("NCTA (Internet & Television Assn.)", "other"),
    "nas": ("National Academies of Sciences", "academic"),
    "georgetown": ("Georgetown University", "academic"),
    "harvard": ("Harvard University", "academic"),
    "jhu": ("Johns Hopkins University", "academic"),
    "stanford": ("Stanford University", "academic"),
    "sio": ("Stanford Internet Observatory", "academic"),
    "upenn": ("University of Pennsylvania", "academic"),
    "utexas": ("University of Texas at Austin", "academic"),
    "ateneo": ("Ateneo de Manila University", "academic"),
    "notredame": ("University of Notre Dame", "academic"),
    "astho": ("ASTHO", "other"),
    "anthc": ("Alaska Native Tribal Health Consortium", "other"),
    "chicago": ("City of Chicago", "other"),
    "kingcounty": ("King County, WA", "other"),
    "bbc": ("BBC (BBC Media Action)", "media"),
    "un": ("United Nations", "multilateral"),
    "who": ("World Health Organization", "multilateral"),
    "unicef": ("UNICEF", "multilateral"),
    "osf": ("Open Society Foundations", "philanthropy"),
    "omidyar": ("Omidyar Network", "philanthropy"),
    "gates": ("Gates Foundation", "philanthropy"),
    "knight": ("Knight Foundation", "philanthropy"),
    "gmail": ("(personal email)", "other"),
}

ORG_DOMAINS = {
    "usaid.gov": "usaid", "subscribe.usaid.gov": "usaid",
    # common OCR misreads of usaid.gov
    "usaid.qov": "usaid", "usaid.cov": "usaid", "usaid.go": "usaid",
    "usaid.goy": "usaid", "ussaid.gov": "usaid",
    "state.gov": "state", "nsc.eop.gov": "nsc", "ostp.eop.gov": "ostp",
    "hhs.gov": "hhs", "cms.hhs.gov": "hhs", "cdc.gov": "cdc",
    "census.gov": "census", "fcdo.gov.uk": "fcdo",
    "fb.com": "meta", "meta.com": "meta", "facebook.com": "meta",
    "google.com": "google", "twitter.com": "twitter",
    "microsoft.com": "microsoft", "amazon.com": "amazon", "ibm.com": "ibm",
    "uber.com": "uber", "telecominfraproject.com": "tip",
    "internews.org": "internews", "internews.eu": "internews",
    "freedomhouse.org": "freedomhouse", "fhi360.org": "fhi360",
    "ifes.org": "ifes", "ndi.org": "ndi", "iri.org": "iri", "ned.org": "ned",
    "irex.org": "irex", "disinformationindex.org": "gdi",
    "freetheslaves.net": "freetheslaves", "victoryfund.org": "victoryfund",
    "hackshackers.com": "hackshackers", "zincnetwork.com": "zinc",
    "dai.com": "dai", "chemonics.com": "chemonics", "norc.org": "norc",
    "wwcglobal.com": "wwcglobal", "wcglobal.com": "wwcglobal",
    "encompassworld.com": "encompass", "lovefrankie.co": "lovefrankie",
    "reingold.com": "reingold", "clcommunications.com": "clcomm",
    "banyanglobal.com": "banyan", "integrallc.com": "integra",
    "peariconsult.com": "pearlconsult", "centampartnership.org": "centam",
    "ncta.com": "ncta", "nas.edu": "nas", "georgetown.edu": "georgetown",
    "hsph.harvard.edu": "harvard", "post.harvard.edu": "harvard",
    "dfci.harvard.edu": "harvard", "jhu.edu": "jhu", "stanford.edu": "stanford",
    "asc.upenn.edu": "upenn", "appc.upenn.edu": "upenn",
    "austin.utexas.edu": "utexas", "ateneo.edu": "ateneo", "nd.edu": "notredame",
    "astho.org": "astho", "anthc.org": "anthc", "cityofchicago.org": "chicago",
    "kingcounty.gov": "kingcounty", "bbc.co.uk": "bbc", "gmail.com": "gmail",
}

# Org suffixes seen in "Last, First EOP/NSC" style headers
ORG_SUFFIXES = {"EOP/NSC": "nsc", "EOP/OSTP": "ostp", "EOP": "eop"}

# Text patterns that count as a mention of an org. Case-sensitive where the
# acronym would otherwise collide with ordinary words.
ORG_KEYWORDS = {
    "usaid": [r"\bUSAID\b"],
    "state": [r"\bDepartment of State\b", r"\bState Department\b"],
    "gec": [r"\bGlobal Engagement Center\b", r"\bGEC\b"],
    "nsc": [r"\bNational Security Council\b", r"\bNSC\b"],
    "ostp": [r"\bOSTP\b"],
    "cdc": [r"\bCDC\b"],
    "cisa": [r"\bCISA\b"],
    "dhs": [r"\bDHS\b", r"\bHomeland Security\b"],
    "dod": [r"\bDepartment of Defense\b", r"\bDoD\b", r"\bPentagon\b"],
    "fcdo": [r"\bFCDO\b"],
    "meta": [r"\bMeta\b", r"\bFacebook\b", r"\bInstagram\b"],
    "google": [r"\bGoogle\b(?!\s+(?:Vault|Docs?|Drive|Doc|Sheets?|Slides?|Forms?|Meet|Calendar|Chat)\b)"],
    "youtube": [r"\bYouTube\b"],
    "jigsaw": [r"\bJigsaw\b"],
    "twitter": [r"\bTwitter\b"],
    "microsoft": [r"\bMicrosoft\b"],
    "tiktok": [r"\bTikTok\b"],
    "telegram": [r"\bTelegram\b"],
    "whatsapp": [r"\bWhatsApp\b"],
    "internews": [r"\bInternews\b"],
    "freedomhouse": [r"\bFreedom House\b"],
    "fhi360": [r"\bFHI ?360\b"],
    "ifes": [r"\bIFES\b"],
    "ndi": [r"\bNDI\b", r"\bNational Democratic Institute\b"],
    "iri": [r"\bIRI\b", r"\bInternational Republican Institute\b"],
    "ned": [r"\bNED\b", r"\bNational Endowment for Democracy\b"],
    "irex": [r"\bIREX\b"],
    "gdi": [r"\bGlobal Disinformation Index\b", r"\bGDI\b", r"\bDisinfo(?:rmation)? Index\b", r"\bdisinformationindex\.org\b"],
    "hackshackers": [r"\bHacks/Hackers\b", r"\bMisinfoCon\b"],
    "firstdraft": [r"\bFirst Draft\b"],
    "dfrlab": [r"\bDFRLab\b", r"\bDigital Forensic Research Lab\b"],
    "atlanticcouncil": [r"\bAtlantic Council\b"],
    "asd": [r"\bAlliance for Securing Democracy\b"],
    "aspen": [r"\bAspen Institute\b"],
    "rand": [r"\bRAND\b"],
    "ifcn": [r"\bIFCN\b", r"\bPoynter\b"],
    "newsguard": [r"\bNewsGuard\b"],
    "graphika": [r"\bGraphika\b"],
    "moonshot": [r"\bMoonshot\b"],
    "zinc": [r"\bZinc Network\b"],
    "dai": [r"\bDAI\b"],
    "chemonics": [r"\bChemonics\b"],
    "norc": [r"\bNORC\b"],
    "nas": [r"\bNational Academies\b"],
    "sio": [r"\bStanford Internet Observatory\b"],
    "bbc": [r"\bBBC\b"],
    "un": [r"\bUnited Nations\b", r"\bUNDP\b"],
    "who": [r"\bWorld Health Organization\b", r"\bWHO\b"],
    "unicef": [r"\bUNICEF\b"],
    "osf": [r"\bOpen Society\b"],
    "omidyar": [r"\bOmidyar\b"],
    "gates": [r"\bGates Foundation\b"],
    "knight": [r"\bKnight Foundation\b"],
    "tip": [r"\bTelecom Infra Project\b"],
    "wwcglobal": [r"\bWWC Global\b"],
    "reingold": [r"\bReingold\b"],
    "lovefrankie": [r"\bLove Frankie\b"],
    "banyan": [r"\bBanyan Global\b"],
    "centam": [r"\bCentAm Partnership\b"],
    "irc": [r"\bInformation Resilience Council\b", r"\bIR Council\b", r"\bIRC\b"],
    "mcc": [r"\bMillennium Challenge (?:Corporation|Account|compact)\b", r"\bMCC\b"],
}
# Ambiguous acronyms only count as a mention of the org when this holds for the document.
# IRC is also the International Rescue Committee; MCC is many things besides the compact agency.
ORG_GATES = {
    "irc": lambda text: bool(re.search(r"Information Resilience Council|\bIR Council\b", text)) or (
        bool(re.search(r"\bIRC\b", text))
        and bool(re.search(r"Information Resilience|irwg@|\bIR Working|\bIR Sub\b|information integrity|"
                           r"\bMDM\b|disinformation|Vera Zakem", text, re.I))
        and not re.search(r"Rescue Committee", text)),
    "mcc": lambda text: bool(re.search(r"Millennium Challenge", text)) or any(
        re.search(r"compact", text[max(0, m.start() - 200): m.end() + 200], re.I)
        for m in re.finditer(r"\bMCC\b", text)),
}
ORG_RE = {k: re.compile("|".join(v)) for k, v in ORG_KEYWORDS.items()}

ALIASES = json.loads((Path(__file__).resolve().parent / "aliases.json").read_text())
ORG_DOMAINS.update(ALIASES.get("domains", {}))
IGNORE_DOMAINS = set(ALIASES.get("ignore_domains", []))
NAME_ALIASES = ALIASES.get("people", {})
DOC_DATES = ALIASES.get("doc_dates", {})

# Header field names, including OCR misreads ("0:" / "‘0:" for "To:", "Ce:" for
# "Cc:") and Spanish ("De:" / "Para:"). The weak ones only count when the line
# holds an address (see WEAK_FIELDS).
HEADER_RE = re.compile(r"^[\s​]*[‘'`\"]?(From|To|Cc|CC|Ce|Bcc|BCC|De|Para|c|0)\s*:[\s​]*(.*)$", re.M)
WEAK_FIELDS = {"0", "c", "De", "Para"}
FROM_FIELDS = {"From", "De"}
HEADER_START = re.compile(r"^\s*[‘'`\"]?(?:From|To|Cc|CC|Ce|Bcc|BCC|Sent|Subject|Date|De|Para|0|Reply)\s*:", re.I)
WEEKDAYS = "Monday|Tuesday|Wednesday|Thursday|Friday|Saturday|Sunday"
# Google Vault sender line: "local@domain Name   Weekday, Month D, YYYY at ...".
# OCR often garbles the address ("og ar Erma R. Hernandez Wednesday, ..."), so the
# prefix is parsed separately (see sender_from_prefix).
VAULT_LINE_RE = re.compile(
    r"^([^\n]*?)\s*\b(?:" + WEEKDAYS + r"),\s+(?:January|February|March|April|May|June|July|August|September|"
    r"October|November|December)\s+\d{1,2},\s+20\d\d\s+at\s+\d", re.M)
EMAIL_TOK = re.compile(r"([\w.+'-]*)@([\w-]+(?:\.[\w-]+)*\.[a-z]{2,})")
NOREPLY = re.compile(r"no-?reply|^calendar-notification$|^drive-shares", re.I)
WROTE_RE = re.compile(
    r"\bOn [^\n]{0,60}?\d{4}(?:,? at \d{1,2}:\d\d(?::\d\d)?\s*[AP]M)?,?\s+([A-Z][\w'’.-]+(?:\s+[A-Z][\w'’.-]+){1,3})\s*\n?\s*"
    r"<\s*([\w.+-]*)@?([\w.-]*\.[a-z]{2,})?[^>\n]{0,40}>\s*\n?\s*wrote:")
WORDS_OK = re.compile(r"^[A-Z][A-Za-z'’.-]*$")
STOP_NAMES = {
    "IR Sub Programs", "DRG Troika", "IR Working", "Working Group", "All USAID",
    "Google Vault", "Eastern Daylight", "Eastern Standard", "Time",
}
NAME_STOPWORDS = {
    "the", "and", "of", "for", "team", "group", "usaid", "drg", "ddi", "programs",
    "troika", "director", "deputy", "office", "bureau", "center", "council",
    "working", "sub", "all", "info", "information", "staff", "list", "mission",
    "eastern", "daylight", "standard", "time", "chief", "lead", "officer",
    "administrator", "scheduling", "request", "task", "force", "anti-corruption",
    "field", "oti", "secretariat", "committee", "desk", "unit", "inbox", "support",
}


# Link / notification domains: nobody's employer, so they never make an org or an affiliation
LINK_DOMAINS = {"docs.google.com", "drive.google.com", "calendar.google.com", "meet.google.com", "groups.google.com",
                "zoom.us", "zoomgov.com", "teams.microsoft.com", "teams.live.com", "bit.ly", "tinyurl.com",
                "ow.ly", "t.co", "lnkd.in", "eventbrite.com", "mailchi.mp", "list-manage.com", "webex.com",
                "zoom.com", "calendly.com", "linkedin.com", "youtu.be"}


def norm_domain(dom):
    """Lower-case a header domain; fold OCR misreads of usaid.gov (usald.gov, usaid.qov, usaid.gav ...)."""
    if not dom:
        return dom
    dom = dom.lower().strip(".")
    if dom in LINK_DOMAINS or any(dom.endswith("." + d) for d in LINK_DOMAINS):
        return None
    if dom != "usaid.gov" and dom[:2] in ("us", "u5", "vs") and dom.count(".") == 1 and len(dom) in range(8, 11) and \
            difflib.SequenceMatcher(None, dom, "usaid.gov").ratio() >= 0.8 and dom not in ORG_DOMAINS:
        return "usaid.gov"
    return dom


def clean_name(raw):
    """Normalise a display name to 'First Last', or None if it isn't a name."""
    if not raw:
        return None
    s = raw.replace("​", " ").strip(" \t,;:<>\"'()[]|")
    s = re.sub(r"\s+", " ", s)
    s = re.sub(r"(\w)- (?=[A-Z])", r"\1-", s)  # "Thomas- Jensen" (line-wrapped hyphen)
    m = re.match(r"^([A-Z][\w'’-]+(?: [A-Z][\w'’-]+)?),\s*([A-Z][\w'’-]+)(?:\s+[A-Z]\.?)?(?:\s+(EOP(?:/\w+)?))?$", s)
    if m:  # "Last, First M. EOP/NSC" / "Orduz Salazar, Santiago"
        s = f"{m.group(2)} {m.group(1)}"
    parts = [p for p in s.split(" ") if p]
    while parts and parts[0] in ("AM", "PM", "at", "On", "Re", "RE", "Hi", "Hello", "Hey", "Dear", "Well",
                                 "Thanks", "Thank", "To", "Cc", "From"):
        parts.pop(0)
    # OCR debris before a full name: "JJ Nico Luping", "EE Kojo Boakye", "Jj Antigone Davis"
    while len(parts) >= 3 and len(parts[0]) <= 2 and not parts[0].endswith("."):
        parts.pop(0)
    while len(parts) > 2 and parts[-1].isupper():
        parts.pop()
    # drop middle initials
    parts = [p for i, p in enumerate(parts) if not (0 < i < len(parts) - 1 and re.fullmatch(r"[A-Z]\.?", p))]
    if not 2 <= len(parts) <= 4:
        return None
    if not all(WORDS_OK.match(p) for p in parts):
        return None
    if any(p.lower().strip(".") in NAME_STOPWORDS for p in parts):
        return None
    if any(len(p.strip(".")) < 2 for p in parts):
        return None
    if any("." in p.rstrip(".") for p in parts):  # "Bierb.com", "Qusaid.gov"
        return None
    if any(re.fullmatch(r"[A-Z]{2,3}", parts[i]) for i in (0, -1)):  # "Jenks BEE": OCR'd redaction box
        return None
    if any(p.endswith("-") for p in parts):
        return None
    if any(not p.isupper() for p in parts):  # "Alexei TROFIM" -> "Alexei Trofim"
        parts = [p.capitalize() if p.isupper() and len(p) > 3 else p for p in parts]
    name = " ".join(parts)
    if name in STOP_NAMES:
        return None
    return name


def _name_or_split(seg):
    """Names in a Vault display-name segment: 'Stephen Wiese', 'Woonacott, Michele D',
    or several comma-separated names when addresses were redacted."""
    seg = re.sub(r"\([^)]*\)?", " ", seg).replace("​", " ")
    seg = re.sub(r"\s+", " ", seg).strip(" ,;")
    seg = re.sub(r"(?:\s+[a-z]\S*)+$", "", seg)  # "Maria Julia Diaz va" (OCR debris)
    if not seg:
        return []
    n = clean_name(seg)
    if n:
        return [n]
    return [x for x in (clean_name(piece) for piece in re.split(r"[,;]", seg)) if x]


def parse_address_list(text):
    """(name|None, domain|None, local|None, org_hint, label) for each address in a header value.

    name is None for a bare or unnamed address (resolved later through the
    address book built from the whole corpus); label is the raw display text.
    """
    out = []
    text = re.sub(r"\s+Reply\s*$", "", text)  # "Reply-To:" split over two lines
    ems = list(EMAIL_TOK.finditer(text))
    # Vault style: "local@domain Display Name, local2@domain2 Other Name, ..."
    for i, m in enumerate(ems):
        before, after = text[:m.start()].rstrip(), text[m.end():]
        if before.endswith("<") or after.lstrip().startswith(">"):
            continue  # angle form, handled below
        end = ems[i + 1].start() if i + 1 < len(ems) else len(text)
        seg = re.split(r"\s{3,}|<", text[m.end():end])[0]
        names = _name_or_split(seg)
        dom, local = m.group(2).lower(), m.group(1) or None
        label = re.sub(r"\s+", " ", re.sub(r"\([^)]*\)?", " ", seg)).strip(" ,;") or None
        out.append((names[0] if names else None, dom, local, None, label))
        out.extend((n, None, None, None, n) for n in names[1:])
    # "Name <local@domain>" or "Name <   >" (redacted)
    for m in re.finditer(r"([^,;<>]+?)\s*<\s*([\w.+-]*)@?([\w.-]*\.[a-z]{2,})?\s*>?", text):
        nm = m.group(1).strip()
        if "@" in nm:
            continue
        hint = None
        for suf, org in ORG_SUFFIXES.items():
            if nm.endswith(suf):
                hint = org
                break
        dom = (m.group(3) or "").lower() or None
        nm2 = re.sub(r"\s*\([^)]*\)\s*$", "", nm)
        last = re.search(r"(?:^|[,;>]\s*)([A-Z][\w'’-]+),\s*$", text[:m.start(1)])
        cn = None
        if last and len(nm2.split()) <= 2:  # "Karasz, Hilary <...>"
            cn = clean_name(f"{last.group(1)}, {nm2}") if len(nm2.split()) == 1 else clean_name(f"{nm2} {last.group(1)}")
        cn = cn or clean_name(nm2)
        if cn:
            out.append((cn, dom, m.group(2) or None, hint, nm))
    # "Last, First X. EOP/NSC" without brackets
    for m in re.finditer(r"([A-Z][\w'’-]+,\s*[A-Z][\w'’-]+(?:\s+[A-Z]\.)?)\s+(EOP/\w+)", text):
        out.append((clean_name(m.group(1)), None, None, ORG_SUFFIXES.get(m.group(2), "eop"), m.group(1)))
    return [o for o in out if o[0] or o[1]]


def sender_from_prefix(pre):
    """(name|None, domain|None, local|None) from the text before the date on a Vault sender line."""
    pre = re.sub(r"\s+", " ", pre.replace("​", " ")).strip()
    pre = re.sub(r"^.*Google Vault - .*$", "", pre)
    dom = local = None
    ems = list(EMAIL_TOK.finditer(pre))
    if ems:
        m = ems[-1]
        dom, local = m.group(2).lower(), m.group(1) or None
        if local and NOREPLY.search(local):
            dom = local = None
        pre = pre[m.end():]
    pre = pre.split("(")[0].strip(" ,;")
    name = clean_name(pre)
    if not name:
        # OCR debris before the name: keep the trailing run of capitalised words
        toks = pre.split()
        run = []
        for t in reversed(toks):
            if re.fullmatch(r"[A-Z][\w'’-]*\.?", t) and not (t.isupper() and len(t) <= 3 and len(t.rstrip(".")) > 1):
                run.insert(0, t)
            else:
                break
        name = clean_name(" ".join(run[-4:])) if len(run) >= 2 else None
    return name, dom, local


def extract_blocks(text):
    """Message blocks [{pos, from: [entries], to: [entries]}] found in one document."""
    blocks = []
    lines_after = lambda pos, n: [l for l in text[pos:pos + 600].split("\n")[1:n + 1]]
    for m in VAULT_LINE_RE.finditer(text):
        pre = m.group(1)
        if re.search(r"\bOn\s*$|^\s*On\b|wrote", pre):
            continue
        nxt = lines_after(m.start(), 3)
        has_to = any(HEADER_RE.match(l) for l in nxt)
        if not (EMAIL_TOK.search(pre) or has_to):
            continue
        name, dom, local = sender_from_prefix(pre)
        if name or (local and dom):
            blocks.append({"pos": m.start(), "from": [(name, dom, local, None, name)], "to": []})
    # quoted replies: "On Thu, Jun 16, 2022 at 1:57 AM Danny Rogers <x@y.org> wrote:"
    for m in WROTE_RE.finditer(text):
        name = clean_name(m.group(1))
        if name:
            dom = (m.group(3) or "").lower() or None
            blocks.append({"pos": m.start(), "from": [(name, dom, m.group(2) or None, None, name)], "to": []})
    for m in HEADER_RE.finditer(text):
        field, value = m.group(1), m.group(2)
        # wrapped header lists: keep reading lines until a blank line or another header
        rest = text[m.end():m.end() + 1500].split("\n")[1:9]
        for ln in rest:
            if not ln.strip() or HEADER_START.match(ln) or VAULT_LINE_RE.match(ln):
                break
            if value.rstrip().endswith((",", ";")) or re.search(r"<[^>]*$", value) or "@" in ln \
                    or not value.strip():
                value += ("" if value.endswith("-") else " ") + ln.strip()
            else:
                break
        if field in WEAK_FIELDS and "@" not in value and "<" not in value:
            continue
        addrs = parse_address_list(value)
        if field in FROM_FIELDS:
            blocks.append({"pos": m.start(), "from": addrs, "to": []})
        else:
            # attach to the nearest preceding block
            prev = [b for b in blocks if b["pos"] <= m.start()]
            if prev:
                max(prev, key=lambda b: b["pos"])["to"].extend(addrs)
            else:
                blocks.append({"pos": m.start(), "from": [], "to": addrs})
    return blocks


def merge_people(people, edges, doc_people):
    """Fold truncated/duplicate names into one person, in place.

    * same email address -> same person
    * a name cut off at a line wrap ("Colin Thomas-", "Lorri Anne") whose key
      is a prefix of exactly one longer name -> that longer name
    """
    alias = {}

    def find(k):
        while k in alias:
            k = alias[k]
        return k

    by_email = {}
    for k in sorted(people, key=lambda k: -sum(people[k]["names"].values())):
        for e in people[k]["emails"]:
            if e in by_email and find(by_email[e]) != find(k):
                alias[find(k)] = find(by_email[e])
            else:
                by_email.setdefault(e, k)
    keys = list(people)
    for k in keys:
        if find(k) != k:
            continue
        stem = k.rstrip("-")
        longer = [o for o in keys if o != k and find(o) == o and o.startswith(stem)
                  and (k.endswith("-") or o[len(stem):len(stem) + 1] == " ")]
        if len(longer) == 1:
            alias[k] = longer[0]
    for k in list(alias):
        tgt, src = people[find(k)], people.pop(k)
        tgt["names"].update(src["names"])
        tgt["orgs"].update(src["orgs"])
        tgt["headerDocs"] |= src["headerDocs"]
        tgt["emails"] |= src["emails"]
        for did, roles in src["docRoles"].items():
            tgt["docRoles"][did] |= roles
    for (a, b) in list(edges):
        ra, rb = sorted((find(a), find(b)))
        ds = edges.pop((a, b))
        if ra != rb:
            edges[(ra, rb)] |= ds
    for did in doc_people:
        doc_people[did] = {find(k) for k in doc_people[did]}
    # display name = the longest variant seen, since short ones are truncations
    for p in people.values():
        p["preferred"] = max(p["names"], key=lambda n: (len(n.split()), p["names"][n]))


def norm_key(name):
    return re.sub(r"[^a-z ]", "", name.lower().replace("’", "'")).strip()


def main():
    docs = [json.loads(line) for line in SRC.open()]
    people = {}  # key -> {name, domains Counter, orgs Counter, docs set}
    edges = collections.defaultdict(set)  # (a,b) sorted -> doc ids
    doc_people = collections.defaultdict(set)

    def touch(name, domain, hint, doc_id, local=None, role="received"):
        name = NAME_ALIASES.get(name, name)
        domain = norm_domain(domain)
        if domain in IGNORE_DOMAINS:
            domain, local = None, None
        key = norm_key(name)
        p = people.setdefault(key, {"names": collections.Counter(), "orgs": collections.Counter(),
                                    "headerDocs": set(), "emails": set(),
                                    "docRoles": collections.defaultdict(set)})
        p["names"][name] += 1
        p["docRoles"][doc_id].add(role)
        if local and domain:
            p["emails"].add(f"{local.lower()}@{domain}")
        org = ORG_DOMAINS.get(domain) if domain else None
        if domain and not org:
            org = "dom:" + domain
        org = org or hint
        if org:
            p["orgs"][org] += 1
        p["headerDocs"].add(doc_id)
        doc_people[doc_id].add(key)
        return key

    doc_blocks = {d["id"]: extract_blocks(d["text"] or "") for d in docs}

    # address book: every "local@domain Name" pair seen anywhere, so a bare
    # "To: vzakem@usaid.gov" can be credited to the person who owns that address
    book = collections.defaultdict(collections.Counter)
    for blocks in doc_blocks.values():
        for b in blocks:
            for n, dm, lo, _h, _l in b["from"] + b["to"]:
                dm = norm_domain(dm)
                if n and lo and dm and dm not in IGNORE_DOMAINS:
                    book[f"{lo.lower()}@{dm}"][NAME_ALIASES.get(n, n)] += 1

    seen_names = collections.Counter(NAME_ALIASES.get(e[0], e[0]) for bl in doc_blocks.values()
                                     for b in bl for e in b["from"] + b["to"] if e[0])

    def resolve(entry):
        n, dm, lo, h, label = entry
        dm = norm_domain(dm)
        if not n and lo and dm and book.get(f"{lo.lower()}@{dm}"):
            n = book[f"{lo.lower()}@{dm}"].most_common(1)[0][0]
        if n:
            # OCR debris glued to a known name: "Po Danny Rogers" -> "Danny Rogers"
            toks = n.split()
            if len(toks) >= 3 and len(toks[0]) <= 3 and seen_names[" ".join(toks[1:])] >= 2:
                n = " ".join(toks[1:])
        return n, dm, lo, h, label

    to_addrs = collections.defaultdict(list)  # doc -> recipient addresses not credited to a person
    for d in docs:
        for b in doc_blocks[d["id"]]:
            frm = [resolve(e) for e in b["from"]]
            rcv = [resolve(e) for e in b["to"]]
            for n, dm, lo, _h, label in rcv:
                if not n and dm and dm not in IGNORE_DOMAINS:
                    addr = f"{lo.lower()}@{dm}" if lo else f"(redacted)@{dm}"
                    if label and label.lower() != (lo or "").lower() and "@" not in label:
                        addr += f" ({label})"
                    if addr not in to_addrs[d["id"]]:
                        to_addrs[d["id"]].append(addr)
            senders = [touch(n, dm, h, d["id"], lo, "sent") for n, dm, lo, h, _ in frm if n]
            rcpts = [touch(n, dm, h, d["id"], lo, "received") for n, dm, lo, h, _ in rcv if n]
            members = sorted(set(senders + rcpts))
            for i, a in enumerate(members):
                for c in members[i + 1:]:
                    edges[(a, c)].add(d["id"])

    merge_people(people, edges, doc_people)

    # Manual overrides from aliases.json
    drop = {k for k, p in people.items() if p["preferred"] in set(ALIASES.get("not_people", []))}
    for k in drop:
        del people[k]
    for e in [e for e in edges if e[0] in drop or e[1] in drop]:
        del edges[e]
    for did in doc_people:
        doc_people[did] -= drop
    for p in people.values():
        p["preferred"] = ALIASES.get("display_names", {}).get(p["preferred"], p["preferred"])
        forced = ALIASES.get("person_orgs", {}).get(p["preferred"])
        if forced is not None:
            p["orgs"] = collections.Counter({o: len(forced) - i for i, o in enumerate(forced)})

    FIRST_NAMES.update(p["preferred"].split()[0] for p in people.values())
    # Body mentions of known people (full name, 2+ tokens)
    name_patterns = {}
    for key, p in people.items():
        p["display"] = p["preferred"]
        variants = [n for n in p["names"] if len(n.split()) >= 2 and len(n) >= 7]
        variants += ALIASES.get("also_known_as", {}).get(p["display"], [])
        if variants:
            alts = "|".join(r"\s+".join(map(re.escape, n.split())) for n in variants)
            name_patterns[key] = re.compile(r"\b(?:" + alts + r")\b")
            p["lastTokens"] = {n.split()[-1] for n in variants}
    mentions = collections.defaultdict(set)
    for d in docs:
        text = d["text"] or ""
        for key, pat in name_patterns.items():
            if any(t in text for t in people[key]["lastTokens"]) and pat.search(text):
                mentions[key].add(d["id"])
                doc_people[d["id"]].add(key)

    # Org mentions in text
    org_docs = collections.defaultdict(set)
    doc_orgs = collections.defaultdict(set)
    for d in docs:
        text = (d["title"] or "") + "\n" + (d["text"] or "")
        for org, pat in ORG_RE.items():
            if pat.search(text) and (org not in ORG_GATES or ORG_GATES[org](text)):
                org_docs[org].add(d["id"])
                doc_orgs[d["id"]].add(org)
    for key, p in people.items():
        for org in p["orgs"]:
            for did in p["headerDocs"]:
                org_docs[org].add(did)
                doc_orgs[did].add(org)

    # Assign stable person ids
    keys = sorted(people, key=lambda k: (-len(people[k]["headerDocs"] | mentions[k]), k))
    pid = {k: f"p{i}" for i, k in enumerate(keys)}

    def org_meta(oid):
        if oid in ORGS:
            return ORGS[oid]
        return (oid[4:], "other")

    all_orgs = set(org_docs)
    for p in people.values():
        all_orgs.update(p["orgs"])
    # an org with no documents and nobody attached is noise unless enrichment researched it
    enriched_ids = set()
    try:
        enriched_ids = set((json.loads((OUT / "enriched" / "orgs.json").read_text()).get("orgs") or {}))
    except (OSError, ValueError, AttributeError):
        pass
    all_orgs = {o for o in all_orgs if org_docs.get(o) or o in enriched_ids
                or any(p["orgs"] and p["orgs"].most_common(1)[0][0] == o for p in people.values())}
    org_list = []
    for oid in sorted(all_orgs):
        name, cat = org_meta(oid)
        members = [pid[k] for k, p in people.items() if p["orgs"] and p["orgs"].most_common(1)[0][0] == oid]
        org_list.append({
            "id": oid, "name": name, "category": cat,
            "domains": sorted(dm for dm, o in ORG_DOMAINS.items() if o == oid) or ([oid[4:]] if oid.startswith("dom:") else []),
            "docs": sorted(org_docs[oid]), "people": members,
        })

    texts_by_id = {d["id"]: d["text"] or "" for d in docs}
    all_variants = {n for q in people.values() for n in q["names"] if len(n.split()) >= 2}
    all_variants |= {v for vs in ALIASES.get("also_known_as", {}).values() for v in vs}
    contexts = {}
    people_list = []
    for k in keys:
        p = people[k]
        pat = name_patterns.get(k)
        all_docs = sorted(p["headerDocs"] | mentions[k])
        ctx, roles = {}, collections.Counter()
        role_src = {}
        others = None
        if pat:
            for did in all_docs:
                text = texts_by_id[did]
                snips = kwic(text, pat, skip_header_lines=True)
                if snips:
                    ctx[did] = snips
                for title in find_titles(text, pat):
                    if others is None:
                        mine = set(p["names"]) | set(ALIASES.get("also_known_as", {}).get(p["display"], []))
                        others = [v for v in all_variants if v not in mine]
                    title = cut_at_names(title, others)
                    if not title:
                        continue
                    key = re.sub(r"[^a-z]", "", title.lower())
                    roles[key] += 1
                    role_src.setdefault(key, (title, did))
        contexts["p:" + pid[k]] = ctx
        people_list.append({
            "id": pid[k], "name": p["display"],
            "orgs": [o for o, _ in p["orgs"].most_common()],
            "headerDocs": sorted(p["headerDocs"]),
            "mentionDocs": sorted(mentions[k] - p["headerDocs"]),
            "sent": sorted(d for d, r in p["docRoles"].items() if "sent" in r),
            "received": sorted(d for d, r in p["docRoles"].items() if "received" in r),
            "roles": [{"title": role_src[t][0], "count": c, "doc": role_src[t][1]}
                      for t, c in roles.most_common(6)],
        })

    for o in org_list:
        oid = o["id"]
        pat = ORG_RE.get(oid)
        ctx, descs = {}, collections.Counter()
        desc_src = {}
        if pat:
            for did in o["docs"]:
                text = texts_by_id[did]
                snips = kwic(text, pat, skip_header_lines=True) or kwic(text, pat, skip_header_lines=False, limit=1)
                if snips:
                    ctx[did] = snips
                for dsc in find_descriptions(text, pat) + consortium_descriptions(text, {oid: pat}).get(oid, []):
                    key = re.sub(r"[^a-z]", "", dsc.lower())[:60]
                    descs[key] += 1
                    desc_src.setdefault(key, (dsc, did))
        contexts["o:" + oid] = ctx
        o["descriptions"] = [{"text": desc_src[t][0], "count": c, "doc": desc_src[t][1]}
                             for t, c in descs.most_common(4)]

    edge_list = [{"a": pid[a], "b": pid[b], "docs": sorted(ds)} for (a, b), ds in edges.items()]

    doc_list = []
    texts = {}
    for d in docs:
        doc_list.append({
            "id": d["id"], "batch": d["batch"], "title": d["title"], "type": d["type"],
            "sourceUrl": d["source_url"], "pages": d.get("page_count") or 0,
            "words": d.get("word_count") or 0, "method": d.get("extraction_method") or "",
            "people": sorted(pid[k] for k in doc_people[d["id"]]),
            "from": sorted(pid[k] for k, p in people.items() if "sent" in p["docRoles"].get(d["id"], ())),
            "to": sorted(pid[k] for k, p in people.items() if "received" in p["docRoles"].get(d["id"], ())),
            "orgs": sorted(doc_orgs[d["id"]]),
            "date": find_date(d["text"] or "", d.get("filename") or "", d["id"]),
        })
        last = thread_last_date(d["text"] or "", doc_list[-1]["date"])
        if last:
            # optional: an email thread's latest message date when later than its first
            doc_list[-1]["dateLast"] = last
        if to_addrs.get(d["id"]):
            # optional: recipients that are mailing lists, redacted or otherwise not a named person
            doc_list[-1]["toAddrs"] = to_addrs[d["id"]]
        texts[d["id"]] = d["text"] or ""

    OUT.mkdir(parents=True, exist_ok=True)
    (OUT / "docs.json").write_text(json.dumps(doc_list, ensure_ascii=False))
    (OUT / "texts.json").write_text(json.dumps(texts, ensure_ascii=False))
    (OUT / "contexts.json").write_text(json.dumps(contexts, ensure_ascii=False))
    (OUT / "entities.json").write_text(json.dumps(
        {"people": people_list, "orgs": org_list, "edges": edge_list}, ensure_ascii=False))
    print(f"docs={len(doc_list)} people={len(people_list)} orgs={len(org_list)} edges={len(edge_list)}", file=sys.stderr)
    sus = [(p["name"], r["title"], suspect_title(r["title"])) for p in people_list for r in p["roles"]
           if suspect_title(r["title"])]
    print(f"title sweep: {len(sus)} suspicious role titles", file=sys.stderr)
    for n, t, why in sus:
        print(f"  [{why}] {n}: {t}", file=sys.stderr)


HEADER_LINE = re.compile(r"^\s*(From|To|Cc|CC|Sent|Date|Subject|Re|RE|Fwd|FW|Fw)\s*:|@")
TITLE_KW = re.compile(
    r"\b(Director|Officer|Lead|Advis[oe]r|Manager|Specialist|Chief|Head|Administrator|Deputy|"
    r"Coordinator|President|Founder|Co-?founder|Counsel|Fellow|Analyst|Ambassador|Secretary|Senior|"
    r"Partner|Researcher|Professor|Consultant|CEO|COO|CTO|Chair|Editor|Strategist|Liaison|Principal|"
    r"Associate|Assistant|Policy|Program|Team)\b", re.I)
PREFIX_TITLES = r"(Deputy Assistant Administrator|Assistant Administrator|Deputy Administrator|Administrator|Ambassador|Senator|Secretary|Under Secretary)"


NOISE = re.compile(
    r"-{3,}\s*page \d+ \([^)]*\)\s*-{3,}"          # page markers
    r"|\[\d\d:\d\d:\d\d(?:\.\d+)? --> \d\d:\d\d:\d\d(?:\.\d+)?\]"  # whisper timestamps
    r"|Google Vault - ")


def denoise(s):
    return NOISE.sub(" ", s)


def snippet_around(text, start, end, before=200, after=260):
    a = max(0, start - before)
    b = min(len(text), end + after)
    pre, hit, post = text[a:start], text[start:end], text[end:b]
    pre = re.sub(r"\s+", " ", denoise(pre))
    post = re.sub(r"\s+", " ", denoise(post))
    if a > 0 and " " in pre:
        pre = "…" + pre[pre.index(" ") + 1:]
    if b < len(text) and " " in post:
        post = post[:post.rindex(" ")] + "…"
    return (pre + "[[" + re.sub(r"\s+", " ", hit) + "]]" + post).strip()


def kwic(text, pat, skip_header_lines, limit=3):
    """Up to `limit` distinct keyword-in-context snippets, match wrapped in [[ ]]."""
    out, seen, taken = [], set(), []
    for m in pat.finditer(text):
        if any(abs(m.start() - t) < 350 for t in taken):
            continue
        ls = text.rfind("\n", 0, m.start()) + 1
        le = text.find("\n", m.end())
        line = text[ls: le if le != -1 else len(text)]
        if skip_header_lines and HEADER_LINE.search(line):
            continue
        s = snippet_around(text, m.start(), m.end())
        sig = re.sub(r"[^a-z]", "", s.lower())[:160]
        if sig in seen:
            continue
        seen.add(sig)
        taken.append(m.start())
        out.append(s)
        if len(out) >= limit * 2:
            break
    # prefer passages of prose over ones full of addresses and header debris
    out.sort(key=lambda x: (x.count("@") + x.count(" Re: "), 0))
    return out[:limit]


UNIT_SEG = re.compile(r"^(?:Bureau|Center|Centre|Office|Division|Directorate|Mission|Unit|Hub|Team|Department)\b")
TITLE_VERBS = re.compile(
    r"\b(?:is|are|was|were|will|would|has|have|had|met|meet|said|says|joined|joins|leads|led|can|could|should|"
    r"may|might|copied|attended|wrote|asked|noted|cover|covers|be|been|being|told|wants|works|worked|did|does|"
    r"spoke|shared|sent|presented|helped|thanked)\b")
TRAILING_JUNK = re.compile(r"(?:[\s,;/&]+(?:and|or|of|in|at|for|to|the|a|an|with|on|from|by|as))+\s*$", re.I)
GENERIC_ONE_WORD = {"team", "policy", "program", "senior", "associate", "partner", "assistant", "principal", "lead"}
TITLE_KW_CAP = re.compile(r"\b(?:" + TITLE_KW.pattern[3:-3] + r")\b")


def cut_title(t):
    """Trim a raw title candidate at separators that end a title."""
    t = re.sub(r"\s+", " ", t).replace("​", "").strip(" ,;:-–—|•")
    for sep in ("·", "•", "●", "▪", "§"):
        t = t.split(sep)[0]
    # "Title | Bureau for X | USAID |": keep org-unit segments, stop at anything else
    segs = [x.strip() for x in t.split("|")]
    keep = [segs[0]]
    for seg in segs[1:]:
        if UNIT_SEG.match(seg) and len(" ".join(keep).split()) <= 8:
            keep.append(seg)
        else:
            break
    return ", ".join(x for x in keep if x and x != "USAID")


def clean_title(t):
    t = cut_title(t)
    t = re.sub(r"^(the|a|an)\s+", "", t, flags=re.I)
    for stop in [". ", "; ", " (", ", a ", ", an ", ", who", " who ", " - ", " – ", "Through:", "Subject", " wrote", "Please "]:
        i = t.find(stop)
        if i > 0:
            t = t[:i]
    t = t.strip(" ,;:-.")
    if len(t) > 110:
        t = t[:110].rsplit(",", 1)[0]
    t = TRAILING_JUNK.sub("", t).strip(" ,;:-./&")
    if not t or len(t) < 4 or len(t.split()) > 16:
        return None
    if not TITLE_KW.search(t) or re.search(r"@|http|signature|www\.|\d{3}|[\[\]:]|\bI'|'ll\b|\bI\b", t, re.I):
        return None
    if t[0].islower() or TITLE_VERBS.search(t):
        return None
    # needs a capitalised title word ("program tracker" alone is not a title), unless it ends in one ("sub-team lead")
    if not TITLE_KW_CAP.search(t) and not re.search(TITLE_KW.pattern + r"\s*$", t, re.I):
        return None
    if len(t.split()) == 1 and t.lower() in GENERIC_ONE_WORD:
        return None
    return t


FIRST_NAMES = set()  # first names of everyone found on headers, filled in main()


def cut_at_names(title, names):
    """Cut a title where another person's name begins ("Team Lead · Molly Dean, Senior Advisor")."""
    cut = len(title)
    # an unknown person introduced the same way: "... DDI Ryan Washburn, Mission Director"
    for m in re.finditer(r"(?<=[\w/)]) ([A-Z][a-z]+) [A-Z][\w'’-]+,? (?:[A-Z][\w&]* ){0,3}" + TITLE_KW_CAP.pattern, title):
        if m.group(1) in FIRST_NAMES and not TITLE_KW.fullmatch(m.group(1)):
            cut = min(cut, m.start())
    for n in names:
        i = title.find(n)
        if i > 0 and not re.search(r"\b(?:to|for)\s+$", title[:i]):  # "Executive Assistant to Nick Clegg" stays
            cut = min(cut, i)
        elif i == 0:
            return None
    if cut < len(title):
        return clean_title(title[:cut])
    return title


def suspect_title(t):
    """Reason a stored title still looks like extraction debris, or ''."""
    checks = [
        (r"[|·•●]", "separator"), (TITLE_VERBS.pattern, "verb"), (r"\d", "digit"),
        (r"(?:\s(?:and|or|of|in|at|for|to|the|with))$", "dangling word"), (r"^[a-z]", "lowercase start"),
    ]
    for rx, why in checks:
        if re.search(rx, t):
            return why
    for m in re.finditer(r"\b([A-Z][a-z]+) [A-Z][\w'’-]+, (?:[A-Z]\w* ){0,2}(?:Senior|Director|Head|Manager|Chief|Advis[oe]r|Lead)", t):
        if m.group(1) in FIRST_NAMES:
            return "second person"
    if len(t.split()) > 14:
        return "too long"
    return ""


def joined_after(text, pos, limit=240):
    """Text after pos; a line break is kept unless the line was long (wrapped paragraph)."""
    chunk = text[pos: pos + limit]
    out, line_start = [], text.rfind("\n", 0, pos) + 1
    first = True
    for ln in chunk.split("\n"):
        full_len = (pos - line_start) + len(ln) if first else len(ln)
        out.append(ln)
        if full_len < 70:
            break
        first = False
    return " ".join(out)


def find_titles(text, pat):
    """Job titles stated next to a person's name in this text."""
    found = []
    for m in pat.finditer(text):
        after = joined_after(text, m.end())
        # "Name, the Co-Founder and Executive Director at X" / "Name | Title"
        mm = re.match(r"\s*(?:\((?:he|she|they)/\w+\))?\s*[,|]\s*(.+)", after)
        if mm:
            t = clean_title(mm.group(1))
            if t:
                found.append(t)
                continue
        # signature block: name alone on its line, title on the next non-empty line
        ls = text.rfind("\n", 0, m.start()) + 1
        le = text.find("\n", m.end())
        line = text[ls: le if le != -1 else len(text)]
        rest = re.sub(r"\((?:he|she|they)/\w+\)|\|\s*signature_\d+|PII", "", line[m.end() - ls:]).strip(" |")
        # name alone on its line (OCR may leave a stray icon glyph like "&" or "»" before it)
        if not re.search(r"\w", line[: m.start() - ls]) and not rest and le != -1:
            nxt = [l.strip() for l in text[le + 1: le + 300].split("\n") if l.strip()][:2]
            if nxt:
                t = clean_title(nxt[0])
                if t:
                    found.append(t)
                    continue
        # "Administrator Samantha Power"
        pm = re.search(PREFIX_TITLES + r"\s+$", text[max(0, m.start() - 40): m.start()])
        if pm:
            found.append(pm.group(1))
    return found


ORG_TYPE = (r"agency|organi[sz]ations?|NGOs?|INGO|non-?profit|company|companies|firm|unit|office|lead|council|"
            r"effort|initiative|network|platform|consortium|institute|foundation|partners?|implementer|IP|contractor|"
            r"body|group|coalition|project|think[- ]tank|charity|outlet|broadcaster|member|subsidiary|arm|"
            r"programme|program|activity|center|centre|bureau|department|division|team|association|union|"
            r"university|lab|laboratory|start-?up|service|federation|alliance|corporation")
ORG_TYPE_RE = re.compile(r"\b(?:" + ORG_TYPE + r")\b", re.I)
DESC_VETO = re.compile(
    r"\b(?:I|I'm|we|we'd|we're|you|your|my|me|great|best|wonderful|remarkable|important|amazing|terrible|"
    r"fantastic|excellent|strong advocate|front for)\b", re.I)
CLAIM_BEFORE = re.compile(r"\b(?:that|claims?|claimed|alleg\w*|accus\w*|narratives?|rumou?rs?|propaganda|"
                          r"highlighted|believes?|whether|if|says?|said|calls?|called|portray\w*|depict\w*)\W+$", re.I)


def _tidy_desc(d, appositive):
    d = d.replace("U.S.", "US").replace("U.S", "US")
    d = re.split(r"[.;:?!]\s|[.;?!]$|\.\d|\s\(|\)|\s[–—-]\s|\s+\d{2,3}\s|\s(?:Dr|Mr|Ms)\.?\s", d)[0]
    if appositive:  # "X, the implementing partner for the MPU, sub-grants ..." -> stop at the closing comma
        inq = False
        for i, ch in enumerate(d):
            if ch in "“”\"":
                inq = ch != "”" and not (ch == '"' and inq)
            elif ch == "," and not inq:
                d = d[:i]
                break
    else:
        d = re.split(r",\s+(?:which|but|while|with|who|on|so|as)\s", d)[0]
    d = d.strip(" ,.:\"“”'")
    if d.count("“") + d.count("”") == 1 or d.count('"') == 1:
        d = d.replace("“", "").replace("”", "").replace('"', "")
    if len(d.split()) > 30 and "," in " ".join(d.split()[:30]):
        d = " ".join(d.split()[:30]).rsplit(",", 1)[0]
    return d


def _desc_ok(d, appositive=False):
    words = d.split()
    if appositive == "by":  # "co-chaired by Meral Karan and Chris Runyon"
        return 3 <= len(words) <= 20 and not DESC_VETO.search(d) and not re.search(r"\b(?:the|of|and|a)$", d)
    if not 3 <= len(words) <= 30 or not ORG_TYPE_RE.search(" ".join(words[:8])):
        return False
    if DESC_VETO.search(d) or re.search(r"@|http|www\.|-----", d):
        return False
    if re.search(r"\b(?:of|the|a|an|to|for|with|and|or|is|are|from|by|in|on|at|that|which|such)$", d):
        return False
    nxt_ok = re.compile(r"(?:of|for|in|at|on|within|with|to|that|which|who|whose|based|focused|formed|founded|"
                        r"funded|mandated|used|dedicated|established|headquartered|registered|owned|led|run|"
                        r"\w+ing|and|or)[,.]?$", re.I)
    head = " ".join(d.split()[:10])
    if not any(not d[tm.end():].split() or d[tm.end():].startswith(",") or nxt_ok.match(d[tm.end():].split()[0])
               for tm in ORG_TYPE_RE.finditer(head)):
        return False  # "the study team selected seven countries ..." is a sentence, not a description
    if appositive and re.search(r"\b(?:is|are|was|were|has|have|had|will|would|can|could|should|makes?|include)\b", d):
        return False
    return True


def find_descriptions(text, pat):
    """How documents describe an org, only when phrased as a description:
    "X, an NGO that ...", "X is the parent company of ...", "X (the lead federal agency ...)",
    "X, one of Meta's Trusted Partners", "X, which is co-chaired by ...", "network analysis firm X"."""
    out = []
    for m in pat.finditer(text):
        before = re.sub(r"\s+", " ", text[max(0, m.start() - 160): m.start()])
        after = re.sub(r"\s+", " ", text[m.end(): m.end() + 400])
        if CLAIM_BEFORE.search(before[-45:]) or re.search(r"\bOn\s+$|\bon\s+$", before[-6:]):
            continue
        cands = []  # (text, appositive?)
        for det in (r"(?:a|an|one of)\s+", r"the\s+(?=[a-z]|[A-Z]\w*[’']s\s)"):
            mm = re.match(r"(?:\s*\([A-Z]{2,}\))?(,\s+|\s+(?:is|was)\s+|\s*\(\s*)(" + det + r".{8,260})", after)
            if mm:
                cands.append((mm.group(2), not mm.group(1).strip(" (").startswith(("is", "was"))))
        mm = re.match(r"(?:\s*\([A-Z]{2,}\))?,\s+which\s+(?:is|was)\s+((?:(?:co-)?(?:chaired|led|run|funded|implemented|managed|owned|"
                      r"operated|housed)\s+by\s+.{4,160})|(?:a|an|the)\s+.{8,200})", after)
        if mm:
            cands.append((mm.group(1), "by" if " by " in mm.group(1)[:40] and not mm.group(1).startswith(("a ", "an ", "the ")) else False))
        # preceding descriptor anchored on a determiner: "according to network analysis firm Graphika",
        # "the media development NGO Internews", "BCO's implementing partner supporting independent media, Internews"
        mb = re.search(r"(?:\b(?:the|a|an|according to|by|from)\s+|\b[A-Z]{2,}[’']s\s+)((?:[a-z][\w-]*\s+){0,3}(?:" + ORG_TYPE +
                       r")(?:\s+(?:supporting|working|based|focused|specializing)\s+[a-z][a-z -]{2,40})?),?\s+$", before)
        if mb and len(mb.group(1).split()) >= 2 and not re.search(
                r"\b(?:of|this|that|these|those|for|to|in|on|with|and|or|our|their|its|his|her)\b", mb.group(1)):
            cands.append((mb.group(1), False))
        for c, appo in cands:
            d = _tidy_desc(c, appo is True)
            if _desc_ok(d, appo):
                out.append(d)
    return out


def consortium_descriptions(text, org_names):
    """{org id: ["member of the CEPPS consortium"]} from "the CEPPS consortium (NDI, IRI, and IFES)"."""
    out = collections.defaultdict(list)
    for m in re.finditer(r"\b(?:the\s+)?([A-Z][\w-]+\s+(?:consortium|Consortium|coalition|alliance))\s*\(([^)]{3,100})\)", text):
        for oid, rx in org_names.items():
            if rx.search(m.group(2)):
                out[oid].append("member of the " + re.sub(r"\s+", " ", m.group(1)))
    for m in re.finditer(r"(?:the\s+)?([A-Z][\w’'-]*(?:\s+[A-Z][\w’'-]*){1,6}(?:\s+\([A-Z]{2,}\))?),?\s+(?:is|was|are)\s+"
                         r"implemented\s+by\s+([A-Z][\w &-]{1,40})", re.sub(r"\s+", " ", text)):
        for oid, rx in org_names.items():
            if rx.match(m.group(2)):
                out[oid].append(f"implementer of the {m.group(1)}")
    return out


MONTHS = "January|February|March|April|May|June|July|August|September|October|November|December"
MON = r"(?:Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)[a-z]*\.?"
MONTH_NUM = {m[:3].lower(): i + 1 for i, m in enumerate(MONTHS.split("|"))}


def _ok(y):
    return 2010 <= int(y) <= 2026


MONRX_FN = (r"(jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|june?|july?|aug(?:ust)?|"
            r"sep(?:t(?:ember)?)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)")


def _valid(y, m, d):
    try:
        datetime.date(int(y), int(m), int(d))
    except ValueError:
        return False
    return _ok(y)


def filename_date(filename):
    """Explicit full date in a file name ('25-feb-2020', '22july2022', '20220622', '011623',
    '6_28_2022'), else ''."""
    f = re.sub(r"-[0-9a-f]{12}(?=\.\w+$)", "", filename.lower())  # drop the content-hash suffix
    B, E = r"(?:^|[^a-z0-9])", r"(?=$|[^a-z0-9])"
    pats = [
        (B + r"(20\d\d)[-_.]?(\d\d)[-_.]?(\d\d)" + E, lambda g: (g[0], g[1], g[2])),
        (B + r"(\d{1,2})[-_ ]?" + MONRX_FN + r"[-_ ]?(20\d\d)" + E, lambda g: (g[2], MONTH_NUM[g[1][:3]], g[0])),
        (B + MONRX_FN + r"[-_ ](\d{1,2})(?:st|nd|rd|th)?[-_ ,]+(20\d\d)" + E, lambda g: (g[2], MONTH_NUM[g[0][:3]], g[1])),
        (B + r"(\d{1,2})[-_](\d{1,2})[-_](20\d\d)" + E, lambda g: (g[2], g[0], g[1])),
        (B + r"(\d\d)(\d\d)(2[0-6])" + E, lambda g: ("20" + g[2], g[0], g[1])),
    ]
    for rx, parts in pats:
        for m in re.finditer(rx, f):
            y, mo, d = parts(m.groups())
            if _valid(y, mo, d):
                return f"{int(y):04d}-{int(mo):02d}-{int(d):02d}"
    return ""


def filename_month(filename):
    """Month named in a file name: 'nov-9-and-15-2021' / 'february 2021' -> YYYY-MM, else ''."""
    f = re.sub(r"-[0-9a-f]{12}(?=\.\w+$)", "", filename.lower())
    m = re.search(r"(?:^|[^a-z0-9])" + MONRX_FN + r"[-_ ](?:\d{1,2}[-_ ](?:and[-_ ]\d{1,2}[-_ ])?)?(20\d\d)(?=$|[^a-z0-9])", f)
    if m and _ok(m.group(2)):
        return f"{m.group(2)}-{MONTH_NUM[m.group(1)[:3]]:02d}"
    return ""


def _text_dates(chunk):
    """(position, YYYY-MM-DD) for 'Month D, YYYY' and 'M/D/YY(YY)' dates in chunk."""
    out = []
    for m in re.finditer(rf"\b({MON})\s+(\d{{1,2}})(?:st|nd|rd|th)?(?:\s*[-–]\s*\d{{1,2}})?,?\s+(20\d\d)\b", chunk):
        tok = m.group(1).rstrip(".").lower()
        mo = MONTH_NUM.get(tok[:3])
        if not any(full.lower().startswith(tok) for full in MONTHS.split("|")) and tok != "sept":
            continue  # "Mark 12, 2023"
        if mo and _valid(m.group(3), mo, m.group(2)):
            out.append((m.start(), f"{m.group(3)}-{mo:02d}-{int(m.group(2)):02d}"))
    for m in re.finditer(r"\b(\d{1,2})/(\d{1,2})/(20\d\d|\d\d)\b", chunk):
        y = m.group(3) if len(m.group(3)) == 4 else "20" + m.group(3)
        if _valid(y, m.group(1), m.group(2)):
            out.append((m.start(), f"{y}-{int(m.group(1)):02d}-{int(m.group(2)):02d}"))
    return out


MSG_DATE_LINE = re.compile(r"(?im)^(?:\W{0,3}(?:sent|date)\s*:[^\n]{0,80}|[^\n]{0,20}\bOn\s[^\n]{0,80}?\d{4}[^\n]{0,60})$")


def thread_last_date(text, first):
    """Latest send date in an email/chat thread (Sent:/Date: lines, "On ... wrote:"), if after `first`."""
    if not first or len(first) < 10:
        return ""
    dates = [dt for m in MSG_DATE_LINE.finditer(text) for _, dt in _text_dates(m.group(0))]
    dates = [x for x in dates if first < x <= f"{int(first[:4]) + 2}{first[4:]}"]
    return max(dates) if dates else ""


def find_date(text, filename="", doc_id=""):
    """Best-guess date as YYYY-MM-DD, or YYYY-MM when only the month is known, or ''.

    Order: a manual override (aliases.json doc_dates); a memo's own "Date:" header;
    an explicit date in the file name; full dates near the top of the text; month-year
    phrases; finally, for otherwise undated docs, the latest full date anywhere in the
    text (month precision unless it sits in the title area).
    """
    if doc_id in DOC_DATES:
        return DOC_DATES[doc_id]["date"]
    head = text[:4000]
    deep = text[:15000]
    fd = filename_date(filename)
    # an email/chat export carries its own send date in the header; the file name
    # usually names the meeting it is about ("... meeting 6_21_2023")
    is_msg = bool(VAULT_LINE_RE.search(text[:800]))
    if fd and not is_msg:
        # a memo header "Date: August 26, 2022" outranks the file name
        m = re.search(r"(?im)^\W{0,3}date\s*:[\s​]*([^\n]{4,40})", text[:1500])
        if m and _text_dates(m.group(1)):
            return _text_dates(m.group(1))[0][1]
        return fd
    for m in re.finditer(rf"\b({MON})\s+(\d{{1,2}})(?:st|nd|rd|th)?(?:\s*[-–]\s*\d{{1,2}})?,?\s+(20\d\d)\b", head):
        if _ok(m.group(3)) and m.group(1)[:3].lower() in MONTH_NUM:
            return f"{m.group(3)}-{MONTH_NUM[m.group(1)[:3].lower()]:02d}-{int(m.group(2)):02d}"
    for m in re.finditer(r"\b(\d{1,2})/(\d{1,2})/(20\d\d)\b", head):
        if 1 <= int(m.group(1)) <= 12 and _ok(m.group(3)):
            return f"{m.group(3)}-{int(m.group(1)):02d}-{int(m.group(2)):02d}"
    for m in re.finditer(r"\b(20\d\d)-(\d\d)-(\d\d)\b", head):
        if _ok(m.group(1)) and 1 <= int(m.group(2)) <= 12:
            return m.group(0)
    # documents cite older events, so for these looser formats take the latest date
    dmy = [f"{m.group(3)}-{MONTH_NUM[m.group(2)[:3].lower()]:02d}-{int(m.group(1)):02d}"
           for m in re.finditer(rf"\b(\d{{1,2}})\s+({MON})\s+(20\d\d)\b", deep)
           if _ok(m.group(3)) and m.group(2)[:3].lower() in MONTH_NUM]
    if dmy:
        return max(dmy)
    if fd:
        return fd
    fn = filename.lower()
    m = re.search(r"(?:^|[-_ ])(\d{1,2})[-_.](\d{1,2})[-_.](\d{2})(?:[-_ .]|$)", fn)
    if m and 1 <= int(m.group(1)) <= 12 and _ok("20" + m.group(3)):
        return f"20{m.group(3)}-{int(m.group(1)):02d}-{int(m.group(2)):02d}"
    if filename_month(filename):
        return filename_month(filename)
    my = [f"{m.group(2)}-{MONTH_NUM[m.group(1)[:3].lower()]:02d}"
          for m in re.finditer(rf"\b({MONTHS})\s+(20\d\d)\b", deep) if _ok(m.group(2))]
    if my:
        return max(my)
    # last resort: clearance tables, comment logs, "(5/11/22)" in a running header
    cite = re.compile(r"Web\.|Retrieved|Accessed|Conference|doi|https?:|Proceedings|Vol\.|pp\.", re.I)
    # numeric dates only: prose dates are often quoted events (or typos of them)
    found = [(p, d) for p, d in _text_dates(text) if re.match(r"\d", text[p])
             and not cite.search(text[max(0, p - 120): p + 120])]
    if found:
        pos, best = max(found, key=lambda x: x[1])
        return best if pos < 500 else best[:7]
    return ""


if __name__ == "__main__":
    main()
