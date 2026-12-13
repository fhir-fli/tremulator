# Network conditions: what guidelines ask, and what links clinicians meet

Written 2026-12-09, after Grey asked how likely the test links are, whether
LiveKit is good enough where we will most likely use it, and what that is
based on.

## Where our test links came from

The five links (P1-P5, SUCCESS.md, Gate 1) were set in the planning corpus
of 2026-09-20 (commit 6e5ab0cb). No source is cited for their numbers. They
are named after kinds of link (rural 2G, congested 3G, satellite), not
measured from any place we will deploy.

| Link | Rate | Round trip (one way) | Loss |
|---|---|---|---|
| P1 rural 2G | 50 kbit/s | 400 ms (200) | 5% |
| P2 congested 3G | 300 kbit/s | 200 ms (100) | 2% |
| P3 satellite | 1 Mbit/s | 700 ms (350) | 1% |

## What the guidelines ask

**ITU-T G.1010 (11/2001), Table I.1/G.1010 "Performance targets for audio and
video applications"**, read from the ITU's free PDF
(https://www.itu.int/rec/T-REC-G.1010-200111-I/en):

- Conversational voice: 4-64 kbit/s; one-way delay "<150 ms preferred",
  "<400 ms limit"; delay variation "< 1 ms"; "< 3% packet loss ratio (PLR)".
- Videophone: 16-384 kbit/s; one-way delay "< 150 ms preferred (Note 4)",
  "<400 ms limit"; "< 1% PLR"; "Lip-synch: < 80 ms". Note 4: "These values
  are to be considered as long-term target values which may not be met by
  current technology."

**ITU-T G.114 (05/2003), clause 4**, read from the ITU's free PDF
(https://www.itu.int/rec/T-REC-G.114-200305-I/en): "Regardless of the type
of application, it is recommended to not exceed a one-way delay of 400 ms
for general network planning". Below 150 ms "most applications, both speech
and non-speech, will experience essentially transparent interactivity". And:
"An example of such an exception is an unavoidable double satellite hop for
a hard-to-reach location".

**American Telemedicine Association, "Core Operational Guidelines for
Telehealth Services Involving Provider-Patient Interactions" (May 2014),
page 11**, read from the copy the State of Alaska adopted by reference
(https://www.commerce.alaska.gov/web/portals/5/pub/NUR-Telehealth-AdoptedByReference.pdf):
live video "should provide such services at a bandwidth of at least 384 Kbps
in each of the downlink and uplink directions. Such services should provide
a minimum of 640 x 480 resolution at 30 frames per second. In some
circumstances, as determined by the health professional, lower or higher
bandwidth and frame rate may be used." And: "The videoconference software
should be able to adapt to changing bandwidth environments without losing
the connection."

### Our links against them

| Link | ATA 384 kbit/s each way | One-way delay the link adds (G.1010: < 150 preferred, < 400 limit) | Measured mouth to ear | G.1010 loss: voice < 3%, video < 1% |
|---|---|---|---|---|
| P1 | below (50) | 200 ms | WhatsApp 690-696 ms (GATE1.md); ours 1,262 ms, LiveKit 9,552 ms (lko/lkl18-20, RESULTS-fair.md) | 5%: over both |
| P2 | below (300) | 100 ms | not settled (GATE1.md) | 2%: voice inside, video over |
| P3 | above (1,000) | 350 ms | ours 478, LiveKit 441 ms (lko/lkl18-20, RESULTS-fair.md) | 1%: voice inside, video not under |

The guidelines' delay is end to end, "mouth-to-ear" (G.114). The link's
delay alone is inside 400 ms on all three; what callers heard on P1 and P3
was over it. P1 and P2 are below ATA's 384 kbit/s floor (which the health
professional may lower) and over G.1010's video loss target; G.1010's
typical videophone rate, 16-384 kbit/s, includes both. P3 meets ATA's rate;
its 1% loss is at, not under, G.1010's video target. P1's loss is over the
voice target too.

## How common these links are

**ITU Facts and Figures 2024, "Mobile network coverage"**
(https://www.itu.int/itu-d/reports/statistics/2024/11/10/ff24-mobile-network-coverage/):
4G reaches 92 per cent of the world's people, 3G or better 96 per cent. "In
low-income countries, however, 4G only reaches about half the population (52
per cent)". "only 30 per cent of rural inhabitants in low-income countries
have 4G coverage". In Africa 14 per cent of people have no mobile broadband.

**ITU Facts and Figures 2026, "Mobile network coverage in urban and rural
areas"**
(https://www.itu.int/itu-d/reports/statistics/2026/10/13/ff26-urban-rural-mobile-network-coverage/):
"only 54 per cent of the rural population in low-income countries covered by
4G". In LDCs, 19 per cent of rural people have no 3G or better.

**ITU, "Refugee camp connectivity assessment, Uganda"** (ITU-D Emergency
Telecommunications, 2026 folder;
https://www.itu.int/en/ITU-D/Emergency-Telecommunications/Documents/2026/Refugees/DCM_RefugeeCamps_Uganda.pdf).
30 camps, 1,561,634 people (UNHCR, 30 June 2023).

- Coverage: 98.9% of camp area has 3G or better; 99.6% has 2G.
- Speedchecker, 12 Oct - 11 Nov 2024: 113 tests from 11 of the 30 camps;
  camp average 19.7 Mbps down, 5.5 Mbps up, 66.7 ms latency. The 8 camps
  with all three numbers ranged 4.5-39.9 Mbps down, 0.7-11.3 Mbps up
  (Kyaki II 0.7 up, 14 tests), 49.3-77.3 ms latency. Three camps had one
  test each and a column missing in the table.
- Ookla, Q2 2024: 18 tests from 6 camps; 12.3 down, 6.0 up, 28.7 ms;
  camp latencies 12-47 ms.
- The source's averages do not reproduce from its own rows. The same 11
  Speedchecker rows carry 19.7/5.5/66.7 on one slide and 21.1/5.1/65.9 on
  another; weighted by test count they give 19.1/5.3/66.7. The Ookla rows
  weighted give 9.9/5.1/31.4, not 12.3/6.0/28.7.
- One satellite provider in the national list (Skylogic, 5 tests): 639 ms
  latency, 11.5 down, 3.6 up. That is P3's kind of delay.

**Rural United States, mobile.** Srinivasavaradhan, Liu and Belding,
"Broadband Access: Assessing the Interplay Between Wireline, Fixed
Wireless, and Mobile Networks in the U.S." (TPRC 2025;
https://ebelding.cs.ucsb.edu/sites/default/files/publications/srinivasavaradhan_tprc_25.pdf),
read from the PDF. Ookla mobile speed tests, 2024, nationwide:

- All mobile tests (Table 2): upload 25th percentile 3.26 Mbit/s, median
  10.52; latency 25th 21 ms, median 29, 75th 41.
- Rural census blocks (Figure 15, text): "60% of rural blocks have average
  upload speeds under 10 Mbps, as opposed to only 35% of urban blocks";
  "75% of urban blocks maintain average latencies below 50 ms, compared to
  60% of rural blocks".
- The national 25th-percentile upload is about 10 times P2's rate and 3
  times P3's. No loss figures. Places with no signal leave no speed tests,
  so they are not in these numbers.

**Loss on a good network.** Tailai Song, Paolo Garza, Michela Meo and
Maurizio Matteo Munafò, "Towards the Detection of Unobservable Losses in
Real-Time Communications" (IEEE LANMAN 2024, doi 10.1109/lanman61958.2024.10621889;
https://iris.polito.it/retrieve/handle/11583/2992039/740282), Table I.
Inbound real-time media (RTP) crossing a university campus's border
routers, Jan-Mar 2020 and Mar 2023, applications mostly unidentified:
1.3% and 0.5% of half-second slices held any lost or too-late packet. The
authors' own 71 Jitsi and Webex calls (Apr 2020 - Jan 2021; Ethernet,
mobile or Wi-Fi): 1.6%. About 40% of lossy slices were followed by another
within 500 ms (losses come in bursts). Where the far ends were is
unknown, and this counts slices with any loss, not a loss rate.

**What a vendor calls enough.** Microsoft, "Prepare your organization's
network for Microsoft Teams"
(https://learn.microsoft.com/en-us/microsoftteams/prepare-network), read
2026-12-10: one-to-one video, kbit/s each way, minimum 150/150 ("up to
240p"), recommended 1,500/1,500; audio minimum 10/10. P2 (300) is twice
Teams' video minimum; P1 (50) is under it and over its audio minimum.

**Disasters: how many cell sites go dead.** FCC Communications
Status Reports (DIRS), read from the PDFs:
- Hurricane Maria, Puerto Rico: 95.6% of cell sites out on 2017-09-23
  (https://docs.fcc.gov/public/attachments/DOC-346860A1.pdf; the FCC notes
  many providers had not yet reported, so it was incomplete); 74.1% still
  out on 2017-10-16 (DOC-347244A1).
- Hurricane Helene, 2024-10-01 (DOC-406055A1): 21.7% out across the area;
  North Carolina 48.7%, Georgia 21.9%; Florida 36.7%, but that is one county (Hamilton, 11 of 30
  sites).
These count dead sites, not how well the surviving ones carry a call. No
source read gives loss or rate on surviving sites.

**Health care, from PubMed** (E-utilities, 2026-12-10; four searches
across disaster, low-resource, MSF and video-quality terms, 100 unique
records;
known positive Delaigue 2018 found; abstracts read):
- MSF's service is store-and-forward: 5,646 cases 2010-2017, median
  answer time fell from 20 h to 5 h (Delaigue et al., J Glob Health 2018, PMID 30574293).
- Refugee telehealth clinic, Australia: "A bandwidth of at least 512 kbps
  and latency of no more than 300 ms was necessary to conduct an adequate
  multipoint videoconference"; 25% of consultations had technical
  problems, mostly sound and drop-outs (Schulz et al., Intern Med J 2014,
  PMID 25051995).
- Video consultations over 4G (University of Queensland group): clinicians rated audio 4.1 and
  video 4.4 of 5 over 50 hours; quality did not track measured loss or
  jitter (Caffery and Smith, J Telemed Telecare 2015, PMID 25766856).
- Myanmar 2025 earthquake, volunteer low-bandwidth service, 359
  consultations: it reached people already online, mostly urban, aged
  15-44 (86%), not the rural epicentre (Thaw et al., NPJ Digit Med 2026,
  PMID 43132831).
- New England hospitals, disaster teleconsultation survey: 94% reported
  internet or cellular good enough for video; rural 86% vs urban 95%;
  kept cellular through an internet outage rural 58% vs urban 84%. The
  authors advise low-bandwidth technology for rural hospitals (Boyle et
  al., JMIR Public Health Surveill 2023, PMID 37368481).

### What these numbers cannot tell us

- A speed test is a few seconds of full load at a moment the user chose. It
  is not the rate a call can hold for minutes, and people test more where
  the signal is good. The camp figures are averages, not medians, from 113
  and 18 tests.
- None of these sources gives packet loss. Loss is what most hurt both apps
  in our tests.
- Nothing found is from Gulu, Honduras, or a disaster area after a storm
  (the Miami group's case). Those are unknown.
- Satellite links in use now: the Uganda list holds one geostationary
  provider. Low-orbit satellite (Starlink) figures were found only in
  summaries, not read in the papers; not used here.

## What this means for the LiveKit comparison

In the one measured place (Uganda's camps), download is mostly 10-60
times P3's rate. Upload is 0.7-11.3 Mbit/s, under 10 times P3 in 7 of 8
camps. Latency is 44-112 ms (Speedchecker) or 12-47 ms (Ookla). The
geostationary satellite users see P3's kind of delay. On a lab link set to
the camps' average (5.26 Mbit/s up, 19.15 down, 67 ms; 0% and 1% loss),
with settings matched as in lab/livekit/PARITY.md, LiveKit and ours were
level: in the three rounds run on a quiet laptop (2, 3 and 5; 6 calls
per app), Alice's frozen time was 3.9-4.1 s/min, nearly all of it the start
hold, and LiveKit's picture was larger (1280 px almost throughout; ours
mostly 960-1280). Rounds 1 and 4 ran while the laptop was busy (every
call's encoders CPU-limited) and are not used. On the slow links LiveKit
fails, also after its view hold was fixed (rerun lkl18-20): on P1, where
neither app showed a picture, its sound was about 10 s late (ours 1.3 s)
and one of 3 calls dropped; on
P2 both picture and sound failed; on P3 its picture froze (sound level
with ours), and asking for its lowest video quality did not pass P3
either (lab/livekit/RESULTS-fair.md).
