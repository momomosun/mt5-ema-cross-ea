# mt5-ema-cross-ea

English | [简体中文](README.md)

MT5 dual-EMA crossover stop-and-reverse Expert Advisor (Chinese comments +
on-chart Chinese info panel). EMA15/EMA60 golden cross goes long, death cross
closes and reverses short — the textbook always-in-market trend-following
frame, plus every fitting a live account actually needs: gap filter, ATR stop,
anchor early-exit, risk-based position sizing, automatic lot reduction on
insufficient margin, and a panel with pause / close-all buttons.

> ⚠️ MA crossover is the most classic — and most naive — strategy family;
> ranging markets will slap it around. The value of this EA is the **complete
> engineering** (filters / risk control / panel / error handling). Backtest in
> the Strategy Tester and forward-test on demo before going live. Trade at
> your own risk.

## Features

- **Golden cross long, death cross reverse short** — symmetric always-in-market logic
- **Gap filter**: after a cross, waits for the two EMAs to separate by N points
  before entering, filtering whipsaw fake signals
- **ATR stop**: dynamic stop at N× ATR; overrides the fixed-point stop when enabled
- **Anchor exit**: closing below the close of N bars ago (a leading signal of the
  EMA turning over) exits early without reversing; can be gated to
  profit-only (lock gains) / loss-only (fast bleed-stop) / always
- **Two sizing modes**: fixed lots, or risk-% of equity sized off the stop distance
- **Auto lot reduction** when margin is insufficient instead of refusing the trade
- **Chinese info panel**: live status, position, P&L, pause toggle and one-click close-all

## Install

1. Copy `EMA_Cross_EA.mq5` into your MT5 data folder under `MQL5/Experts/`
   (MT5 menu: File → Open Data Folder)
2. Compile in MetaEditor (F7), or restart MT5 and refresh the Navigator
3. Drag onto a chart and enable algo trading

Works fine under Wine / Linux MT5; the Chinese panel renders correctly.

## Main parameters

| Parameter | Default | Description |
|---|---|---|
| `InpFastEMA` / `InpSlowEMA` | 15 / 60 | Fast / slow EMA period |
| `InpLotMode` | fixed | Fixed lots, or risk-% of equity |
| `InpFixedLot` | 0.10 | Fixed lot size |
| `InpRiskPercent` | 1.0 | Per-trade risk (% of equity), risk mode only |
| `InpSLPoints` / `InpTPPoints` | 0 / 0 | Hard SL/TP in points; 0 = none, exit on opposite cross |
| `InpUseGapFilter` | true | Gap filter switch |
| `InpMinGapPoints` | 20 | Minimum EMA separation after a cross (points) |
| `InpUseATRSL` | true | ATR stop switch (overrides fixed-point stop) |
| `InpATRPeriod` / `InpATRMult` | 14 / 3.0 | ATR period / multiplier |
| `InpUseAnchorExit` | true | Anchor exit switch |
| `InpAnchorBars` | 60 | Anchor lookback bars |
| `InpAnchorPnlMode` | always | Anchor exit gate (always / profit-only / loss-only) |
| `InpMagic` | 156001 | Magic number |
| `InpShowPanel` | true | Show the info panel |

## License

MIT
