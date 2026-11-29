# Cases behind the 2026-11-28 acoustic-verification spike (spec §3). Recordings live
# in ~/Library/Application Support/Dhikr/eval-set (outside git).
T2 = lambda s, k=2: " ".join([s] * k)
NASIR = "حسبي الله ونعم الوكيل نعم المولى ونعم النصير"; LABEL = "الله ونعم الوكيل نعم المولي ونعم النثير"
ARSHI = "حسبي الله لا اله الا هو عليه توكلت وهو رب العرش العظيم"; ARSHI_ALLAH = "حسبي الله لا اله الا الله عليه توكلت وهو رب العرش العظيم"
DISC2 = "لا اله الا الله وعليك توكلت"
# canonical text vs the miner's text-consensus label (canonical won by 5-15 nats in 3/3)
for t in (15.01, 26.24, 37.35):
    rep("08-47-58Z", t, [("canonical x2", T2(NASIR)), ("miner label x2", T2(LABEL)), ("hasbunallah x2", T2("حسبنا الله ونعم الوكيل"))])
# inconclusive: canonical Hasbiyallahu fits poorly (wording? cap-cut edges?)
for t in (60.77, 73.60):
    rep("08-47-58Z", t, [("arshi(هو) x2", T2(ARSHI)), ("arshi(هو) x3", T2(ARSHI, 3)), ("arshi(الله) x2", T2(ARSHI_ALLAH)), ("arshi(الله) x3", T2(ARSHI_ALLAH, 3)), ("discovered x3", T2(DISC2, 3))])
rep("06-45-11Z", 108.38, [("arshi(هو) x3", T2(ARSHI, 3)), ("arshi(هو) x4", T2(ARSHI, 4))])
# known phrase vs a false discovery made from its blur (known won by 8 nats)
rep("21-14-39Z", 39.09, [("old discovery x4", T2("لا يستغفره الله", 4))], loop=("استغفر الله", 3, 9))
rep("21-14-39Z", 26.59, [], loop=("استغفر الله", 3, 9))
# guided earbud session: phrase-loop counts (≈8 total vs pipeline 6)
for t in (6.96, 12.44, 18.58, 27.60, 31.60):
    rep("21-19-36Z", t, [], loop=("استغفر الله", 1, 8))
# negative control: tahlil scored as istighfar (-137), tahlil loop count exactly 7
rep("06-45-11Z", 68.09, [("istighfar x7", T2("استغفر الله", 7))], loop=("لا اله الا الله", 5, 9))

# 22-59-08Z second-look regression: a saved custom long istighfar was blurred into
# the rotated false discovery `غفور استغفر الله العظيم الا الله`. The true phrase
# wins in every segment; clean margins are large. Also pins the tokenizer contract:
# score valid spaced Arabic, never the compact matching key.
FULL_ISTIGHFAR = "استغفر الله العظيم ان الله غفور رحيم"
FALSE_ISTIGHFAR_ROTATION = "غفور استغفر الله العظيم الا الله"
for t, n in ((15.52, 2), (19.94, 1), (35.04, 2), (46.77, 2), (59.95, 2)):
    rep("22-59-08Z", t, [("full custom x%d" % n, T2(FULL_ISTIGHFAR, n) if n == 2 else FULL_ISTIGHFAR), ("false rotation x%d" % n, T2(FALSE_ISTIGHFAR_ROTATION, n) if n == 2 else FALSE_ISTIGHFAR_ROTATION)])
rep("22-59-08Z", 59.95, [("fully compact x2", T2("استغفراللهالعظيماناللهغفوررحيم", 2)), ("missing space x2", T2("استغفرالله العظيم ان الله غفور رحيم", 2))])
