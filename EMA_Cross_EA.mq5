//+------------------------------------------------------------------+
//|                                                 EMA_Cross_EA.mq5 |
//|   EMA15/EMA60 金叉做多、死叉平仓反手做空（永远在场），带信息面板 |
//+------------------------------------------------------------------+
#property version     "1.23"
#property description "EMA快慢线交叉反手EA：金叉买入，死叉平多反手做空；可选间距过滤、ATR止损、锚点提前出场；保证金不足自动降手数；面板含暂停/一键平仓"

#include <Trade\Trade.mqh>

//--- 锚点出场生效条件
enum ENUM_ANCHOR_PNL_MODE
  {
   ANCHOR_ALWAYS      = 0,  // 总是启用
   ANCHOR_PROFIT_ONLY = 1,  // 仅浮盈时(锁利润,浮亏交给止损)
   ANCHOR_LOSS_ONLY   = 2   // 仅浮亏时(快速止血,浮盈单让利润奔跑)
  };

//--- 手数模式
enum ENUM_LOT_MODE
  {
   LOT_FIXED        = 0,  // 固定手数
   LOT_RISK_PERCENT = 1   // 按净值风险%（需设硬止损才生效）
  };

input group "===== 均线参数 ====="
input int                InpFastEMA = 15;          // 快线EMA周期
input int                InpSlowEMA = 60;          // 慢线EMA周期
input ENUM_APPLIED_PRICE InpPrice   = PRICE_CLOSE; // 应用价格

input group "===== 仓位与风控 ====="
input ENUM_LOT_MODE InpLotMode     = LOT_FIXED; // 手数模式
input double        InpFixedLot    = 0.10;      // 固定手数
input double        InpRiskPercent = 1.0;       // 单笔风险(净值%)
input int           InpSLPoints    = 0;         // 硬止损(点; 0=不设, 靠反向交叉出场)
input int           InpTPPoints    = 0;         // 硬止盈(点; 0=不设)

input group "===== 过滤与ATR止损 ====="
input bool   InpUseGapFilter = true;  // 间距过滤开关(交叉后等两线拉开再进场)
input int    InpMinGapPoints = 20;    // 最小间距(点)
input bool   InpUseATRSL     = true;  // ATR止损开关(开启后覆盖固定点止损)
input int    InpATRPeriod    = 14;    // ATR周期
input double InpATRMult      = 3.0;   // ATR倍数

input group "===== 锚点出场 ====="
input bool InpUseAnchorExit             = true;          // 锚点出场开关(收盘破N根前收盘=均线拐头,提前离场不反手)
input int  InpAnchorBars                = 60;            // 锚点回看根数
input ENUM_ANCHOR_PNL_MODE InpAnchorPnlMode = ANCHOR_ALWAYS; // 锚点出场生效条件

input group "===== 交易设置 ====="
input ulong InpMagic    = 156001; // 魔术号
input int   InpSlippage = 30;     // 最大滑点(点)

input group "===== 面板 ====="
input bool InpShowPanel = true; // 显示面板
input int  InpPanelX    = 10;   // 面板X偏移
input int  InpPanelY    = 30;   // 面板Y偏移

CTrade       g_trade;
int          g_hFast   = INVALID_HANDLE;
int          g_hSlow   = INVALID_HANDLE;
int          g_hATR    = INVALID_HANDLE;
datetime     g_lastBar = 0;
bool         g_paused  = false;
int          g_pending = 0;   // 间距过滤待入场方向: 1=等多, -1=等空, 0=无
bool         g_anchorArmed = false;   // 锚点武装: 持仓期间锚点条件对我方有利过一次才true
const string PFX       = "EMAX_";
const string PANEL_FONT = "Microsoft YaHei";

//+------------------------------------------------------------------+
//| 初始化                                                           |
//+------------------------------------------------------------------+
int OnInit()
  {
   if(InpFastEMA >= InpSlowEMA)
     {
      Alert("参数错误：快线周期必须小于慢线周期");
      return(INIT_PARAMETERS_INCORRECT);
     }

   g_hFast = iMA(_Symbol, PERIOD_CURRENT, InpFastEMA, 0, MODE_EMA, InpPrice);
   g_hSlow = iMA(_Symbol, PERIOD_CURRENT, InpSlowEMA, 0, MODE_EMA, InpPrice);
   if(g_hFast == INVALID_HANDLE || g_hSlow == INVALID_HANDLE)
     {
      Alert("EMA指标句柄创建失败");
      return(INIT_FAILED);
     }
   if(InpUseAnchorExit && InpAnchorBars <= 0)
     {
      Alert("参数错误：锚点回看根数必须大于0");
      return(INIT_PARAMETERS_INCORRECT);
     }
   if(InpUseATRSL)
     {
      if(InpATRPeriod <= 0 || InpATRMult <= 0)
        {
         Alert("参数错误：ATR周期和倍数必须大于0");
         return(INIT_PARAMETERS_INCORRECT);
        }
      g_hATR = iATR(_Symbol, PERIOD_CURRENT, InpATRPeriod);
      if(g_hATR == INVALID_HANDLE)
        {
         Alert("ATR指标句柄创建失败");
         return(INIT_FAILED);
        }
     }

   g_trade.SetExpertMagicNumber(InpMagic);
   g_trade.SetDeviationInPoints(InpSlippage);
   g_trade.SetTypeFillingBySymbol(_Symbol);

   if(InpShowPanel && !MQLInfoInteger(MQL_OPTIMIZATION))
      CreatePanel();
   EventSetTimer(1);
   return(INIT_SUCCEEDED);
  }

//+------------------------------------------------------------------+
//| 卸载                                                             |
//+------------------------------------------------------------------+
void OnDeinit(const int reason)
  {
   EventKillTimer();
   if(g_hFast != INVALID_HANDLE) IndicatorRelease(g_hFast);
   if(g_hSlow != INVALID_HANDLE) IndicatorRelease(g_hSlow);
   if(g_hATR  != INVALID_HANDLE) IndicatorRelease(g_hATR);
   ObjectsDeleteAll(0, PFX);
   ChartRedraw();
  }

//+------------------------------------------------------------------+
//| 每个tick                                                         |
//+------------------------------------------------------------------+
void OnTick()
  {
   datetime cur = iTime(_Symbol, PERIOD_CURRENT, 0);
   if(cur != g_lastBar)   // 只在新K线出现时检查信号，用已收盘K线判交叉
     {
      g_lastBar = cur;
      CheckSignal();
     }
   UpdatePanel();
  }

//+------------------------------------------------------------------+
//| 定时器：周末/无tick时也刷新面板                                  |
//+------------------------------------------------------------------+
void OnTimer()
  {
   UpdatePanel();
  }

//+------------------------------------------------------------------+
//| 信号检查：用 bar1/bar2 两根已收盘K线判断交叉                     |
//+------------------------------------------------------------------+
void CheckSignal()
  {
   if(Bars(_Symbol, PERIOD_CURRENT) < InpSlowEMA + 3)
      return;

   double f[], s[];
   ArraySetAsSeries(f, true);
   ArraySetAsSeries(s, true);
   if(CopyBuffer(g_hFast, 0, 0, 3, f) < 3 || CopyBuffer(g_hSlow, 0, 0, 3, s) < 3)
      return;

   bool crossUp = (f[2] <= s[2] && f[1] > s[1]);   // 金叉
   bool crossDn = (f[2] >= s[2] && f[1] < s[1]);   // 死叉

   bool canTrade = !g_paused
                   && TerminalInfoInteger(TERMINAL_TRADE_ALLOWED)
                   && MQLInfoInteger(MQL_TRADE_ALLOWED);

   if(canTrade)
      CheckAnchorExit();   // 锚点出场先于交叉逻辑，同根K线死叉照常接管反手

   if(crossUp || crossDn)
     {
      if(!canTrade)
        {
         Print(g_paused ? "信号出现但EA已暂停，忽略" : "信号出现但自动交易未开启，忽略");
         return;
        }
      if(crossUp)
        {
         ClosePositions(POSITION_TYPE_SELL);   // 交叉必平反向仓，间距过滤只挡新入场
         if(InpUseGapFilter)
           {
            g_pending = 1;
            PrintFormat("金叉信号：平空，等待间距达到 %d 点后做多", InpMinGapPoints);
           }
         else
           {
            g_pending = 0;
            Print("金叉信号：平空反手做多");
            if(!HasPosition(POSITION_TYPE_BUY))
               OpenPosition(true);
           }
        }
      else
        {
         ClosePositions(POSITION_TYPE_BUY);
         if(InpUseGapFilter)
           {
            g_pending = -1;
            PrintFormat("死叉信号：平多，等待间距达到 %d 点后做空", InpMinGapPoints);
           }
         else
           {
            g_pending = 0;
            Print("死叉信号：平多反手做空");
            if(!HasPosition(POSITION_TYPE_SELL))
               OpenPosition(false);
           }
        }
     }

   // 间距确认入场（交叉当根间距已达标则立即进）
   if(InpUseGapFilter && g_pending != 0 && canTrade)
     {
      double gapPts = (f[1] - s[1]) / _Point;
      if(g_pending == 1 && gapPts >= InpMinGapPoints)
        {
         PrintFormat("间距 %.0f 点达标，做多", gapPts);
         if(!HasPosition(POSITION_TYPE_BUY))
            OpenPosition(true);
         g_pending = 0;
        }
      else if(g_pending == -1 && -gapPts >= InpMinGapPoints)
        {
         PrintFormat("间距 %.0f 点达标，做空", -gapPts);
         if(!HasPosition(POSITION_TYPE_SELL))
            OpenPosition(false);
         g_pending = 0;
        }
     }
  }

//+------------------------------------------------------------------+
//| 锚点出场：收盘破N根前收盘 ⟺ SMA(N)拐头（对EMA为近似），提前离场  |
//| 只平仓不反手，反手仍等真交叉信号                                 |
//| 武装机制：金叉常发生在锚点仍破位的趋势早期，故进场后锚点须先     |
//| "对我方有利"一次才武装生效，保护新仓位不被秒踢                   |
//+------------------------------------------------------------------+
void CheckAnchorExit()
  {
   if(!InpUseAnchorExit) return;
   if(Bars(_Symbol, PERIOD_CURRENT) < InpAnchorBars + 3) return;

   bool hasLong  = HasPosition(POSITION_TYPE_BUY);
   bool hasShort = HasPosition(POSITION_TYPE_SELL);
   if(!hasLong && !hasShort) return;

   double closeCur    = iClose(_Symbol, PERIOD_CURRENT, 1);
   double closeAnchor = iClose(_Symbol, PERIOD_CURRENT, 1 + InpAnchorBars);
   if(closeCur <= 0 || closeAnchor <= 0) return;

   double pnl = FloatingPnL();
   bool pnlAllows = !(InpAnchorPnlMode == ANCHOR_PROFIT_ONLY && pnl <= 0)
                 && !(InpAnchorPnlMode == ANCHOR_LOSS_ONLY   && pnl >= 0);

   if(hasLong)
     {
      if(!g_anchorArmed && closeCur > closeAnchor)
        {
         g_anchorArmed = true;
         PrintFormat("锚点已武装(多)：收盘 %s 站上 %d 根前锚点 %s",
                     DoubleToString(closeCur, _Digits), InpAnchorBars, DoubleToString(closeAnchor, _Digits));
        }
      if(g_anchorArmed && pnlAllows && closeCur < closeAnchor)
        {
         PrintFormat("锚点出场：收盘 %s 跌破 %d 根前锚点 %s，平多（不反手，等下次交叉）",
                     DoubleToString(closeCur, _Digits), InpAnchorBars, DoubleToString(closeAnchor, _Digits));
         ClosePositions(POSITION_TYPE_BUY);
        }
     }
   if(hasShort)
     {
      if(!g_anchorArmed && closeCur < closeAnchor)
        {
         g_anchorArmed = true;
         PrintFormat("锚点已武装(空)：收盘 %s 跌破 %d 根前锚点 %s",
                     DoubleToString(closeCur, _Digits), InpAnchorBars, DoubleToString(closeAnchor, _Digits));
        }
      if(g_anchorArmed && pnlAllows && closeCur > closeAnchor)
        {
         PrintFormat("锚点出场：收盘 %s 升破 %d 根前锚点 %s，平空（不反手，等下次交叉）",
                     DoubleToString(closeCur, _Digits), InpAnchorBars, DoubleToString(closeAnchor, _Digits));
         ClosePositions(POSITION_TYPE_SELL);
        }
     }
  }

//+------------------------------------------------------------------+
//| 本EA持仓浮动盈亏合计                                             |
//+------------------------------------------------------------------+
double FloatingPnL()
  {
   double pnl = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0 || !PositionSelectByTicket(ticket)) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol)  continue;
      if(PositionGetInteger(POSITION_MAGIC) != (long)InpMagic) continue;
      pnl += PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);
     }
   return pnl;
  }

//+------------------------------------------------------------------+
//| 开仓                                                             |
//+------------------------------------------------------------------+
void OpenPosition(const bool isBuy)
  {
   double price = SymbolInfoDouble(_Symbol, isBuy ? SYMBOL_ASK : SYMBOL_BID);

   int slPoints = InpSLPoints;
   if(InpUseATRSL)
     {
      double atr[];
      ArraySetAsSeries(atr, true);
      if(g_hATR == INVALID_HANDLE || CopyBuffer(g_hATR, 0, 0, 2, atr) < 2 || atr[1] <= 0)
         Print("ATR读取失败，退回固定点止损");
      else
         slPoints = (int)MathRound(atr[1] * InpATRMult / _Point);
     }
   long stopsLevel = SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL);
   if(slPoints > 0 && slPoints < stopsLevel)
      slPoints = (int)stopsLevel;   // 不小于券商最小停损距离

   double sl = 0, tp = 0;
   if(slPoints > 0)
      sl = NormalizeDouble(isBuy ? price - slPoints*_Point : price + slPoints*_Point, _Digits);
   if(InpTPPoints > 0)
      tp = NormalizeDouble(isBuy ? price + InpTPPoints*_Point : price - InpTPPoints*_Point, _Digits);

   double lots = CalcLots(slPoints);
   if(lots <= 0)
     {
      Print("手数计算结果<=0，放弃开仓");
      return;
     }
   lots = ClampLotsByMargin(isBuy, lots, price);
   if(lots <= 0)
      return;   // 保证金不足，ClampLotsByMargin 已打日志

   bool ok = isBuy ? g_trade.Buy(lots, _Symbol, 0.0, sl, tp, "EMA cross up")
                   : g_trade.Sell(lots, _Symbol, 0.0, sl, tp, "EMA cross down");
   uint rc = g_trade.ResultRetcode();
   if(!ok || (rc != TRADE_RETCODE_DONE && rc != TRADE_RETCODE_PLACED))
      PrintFormat("开仓失败 retcode=%u (%s)", rc, g_trade.ResultRetcodeDescription());
   else
     {
      g_anchorArmed = false;   // 新仓位锚点重新从未武装开始
      PrintFormat("开仓成功 %s %.2f手 @%s SL=%s", isBuy ? "BUY" : "SELL", lots,
                  DoubleToString(g_trade.ResultPrice(), _Digits),
                  sl > 0 ? DoubleToString(sl, _Digits) : "无");
     }
  }

//+------------------------------------------------------------------+
//| 平仓：dir = POSITION_TYPE_BUY/SELL，-1 = 全部                    |
//+------------------------------------------------------------------+
void ClosePositions(const int dir)
  {
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0 || !PositionSelectByTicket(ticket)) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol)  continue;
      if(PositionGetInteger(POSITION_MAGIC) != (long)InpMagic) continue;
      if(dir >= 0 && PositionGetInteger(POSITION_TYPE) != dir) continue;
      if(!g_trade.PositionClose(ticket))
         PrintFormat("平仓失败 ticket=%I64u retcode=%u", ticket, g_trade.ResultRetcode());
     }
  }

//+------------------------------------------------------------------+
//| 是否已有指定方向持仓                                             |
//+------------------------------------------------------------------+
bool HasPosition(const int dir)
  {
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0 || !PositionSelectByTicket(ticket)) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol)  continue;
      if(PositionGetInteger(POSITION_MAGIC) != (long)InpMagic) continue;
      if(PositionGetInteger(POSITION_TYPE) == dir)
         return true;
     }
   return false;
  }

//+------------------------------------------------------------------+
//| 手数计算                                                         |
//+------------------------------------------------------------------+
double CalcLots(const int slPoints)
  {
   if(InpLotMode == LOT_FIXED)
      return NormalizeLots(InpFixedLot);
   if(slPoints <= 0)
     {
      Print("风险%模式需设硬止损，本单退回固定手数");
      return NormalizeLots(InpFixedLot);
     }
   double tickVal  = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE);
   double tickSize = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   if(tickVal <= 0 || tickSize <= 0)
      return NormalizeLots(InpFixedLot);
   double moneyPerPointPerLot = tickVal / tickSize * _Point;
   double riskMoney = AccountInfoDouble(ACCOUNT_EQUITY) * InpRiskPercent / 100.0;
   return NormalizeLots(riskMoney / (slPoints * moneyPerPointPerLot));
  }

//+------------------------------------------------------------------+
//| 保证金保护：下单前预检，不够就降手数，连最小手数都不够则跳过     |
//+------------------------------------------------------------------+
double ClampLotsByMargin(const bool isBuy, double lots, const double price)
  {
   ENUM_ORDER_TYPE type = isBuy ? ORDER_TYPE_BUY : ORDER_TYPE_SELL;
   double freeMargin = AccountInfoDouble(ACCOUNT_MARGIN_FREE);
   double budget = freeMargin * 0.95;   // 留5%缓冲
   double margin = 0;
   if(!OrderCalcMargin(type, _Symbol, lots, price, margin) || margin <= 0)
      return lots;                      // 算不出来交给服务器判
   if(margin <= budget)
      return lots;
   double scaled = NormalizeLots(lots * budget / margin);
   if(OrderCalcMargin(type, _Symbol, scaled, price, margin) && margin > budget)
     {
      PrintFormat("保证金不足：连 %.2f 手都开不起(需 %.2f, 可用 %.2f)，跳过本单",
                  scaled, margin, freeMargin);
      return 0.0;
     }
   PrintFormat("保证金保护：手数 %.2f 降为 %.2f (可用保证金 %.2f)", lots, scaled, freeMargin);
   return scaled;
  }

//+------------------------------------------------------------------+
//| 手数规范化：对齐步长并限制在最小/最大之间                        |
//+------------------------------------------------------------------+
double NormalizeLots(double lots)
  {
   double minL = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   double maxL = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
   double step = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
   if(step > 0)
      lots = MathFloor(lots / step) * step;
   return MathMax(minL, MathMin(maxL, lots));
  }

//+------------------------------------------------------------------+
//| 周期名，如 M15 / H1                                              |
//+------------------------------------------------------------------+
string TFString()
  {
   string s = EnumToString(_Period);
   StringReplace(s, "PERIOD_", "");
   return s;
  }

//+------------------------------------------------------------------+
//| 创建面板                                                         |
//+------------------------------------------------------------------+
void CreatePanel()
  {
   int x = InpPanelX, y = InpPanelY;
   PanelRect(PFX + "BG", x, y, 250, 252);
   PanelLabel(PFX + "TITLE",  x + 12, y + 8,   "EMA交叉反手EA v1.23", clrWhite, 10);
   PanelLabel(PFX + "SYM",    x + 12, y + 30,  _Symbol + "  " + TFString(), clrSilver, 9);
   PanelLabel(PFX + "STATUS", x + 12, y + 52,  "状态: --", clrLime, 9);
   PanelLabel(PFX + "TREND",  x + 12, y + 74,  "趋势: --", clrSilver, 9);
   PanelLabel(PFX + "EMA",    x + 12, y + 96,  "EMA: --", clrSilver, 8);
   PanelLabel(PFX + "SIG",    x + 12, y + 118, "信号: --", clrSilver, 9);
   PanelLabel(PFX + "ANCHOR", x + 12, y + 140, "锚点: --", clrSilver, 9);
   PanelLabel(PFX + "POS",    x + 12, y + 162, "持仓: 无", clrSilver, 9);
   PanelLabel(PFX + "PNL",    x + 12, y + 184, "浮动盈亏: --", clrSilver, 9);
   PanelButton(PFX + "BTN_PAUSE", x + 12,  y + 212, 108, 28, "暂停交易", C'70,90,130');
   PanelButton(PFX + "BTN_CLOSE", x + 130, y + 212, 108, 28, "一键平仓", C'150,60,60');
   ChartRedraw();
  }

//+------------------------------------------------------------------+
//| 刷新面板                                                         |
//+------------------------------------------------------------------+
void UpdatePanel()
  {
   if(!InpShowPanel || MQLInfoInteger(MQL_OPTIMIZATION))
      return;

   // 状态行
   string st;
   color  stc;
   if(!TerminalInfoInteger(TERMINAL_TRADE_ALLOWED)) { st = "状态: 自动交易未开启"; stc = clrOrange; }
   else if(g_paused)                                { st = "状态: 已暂停";         stc = clrYellow; }
   else                                             { st = "状态: 运行中";         stc = clrLime;   }
   ObjectSetString(0, PFX + "STATUS", OBJPROP_TEXT, st);
   ObjectSetInteger(0, PFX + "STATUS", OBJPROP_COLOR, stc);

   long spread = SymbolInfoInteger(_Symbol, SYMBOL_SPREAD);
   ObjectSetString(0, PFX + "SYM", OBJPROP_TEXT,
                   StringFormat("%s  %s   点差:%d", _Symbol, TFString(), (int)spread));

   // 趋势与EMA值
   double fv[], sv[];
   ArraySetAsSeries(fv, true);
   ArraySetAsSeries(sv, true);
   if(CopyBuffer(g_hFast, 0, 0, 2, fv) == 2 && CopyBuffer(g_hSlow, 0, 0, 2, sv) == 2)
     {
      bool up = fv[0] > sv[0];
      ObjectSetString(0, PFX + "TREND", OBJPROP_TEXT, up ? "趋势: 多头 (快线在上)" : "趋势: 空头 (快线在下)");
      ObjectSetInteger(0, PFX + "TREND", OBJPROP_COLOR, up ? clrLime : clrOrangeRed);
      ObjectSetString(0, PFX + "EMA", OBJPROP_TEXT,
                      StringFormat("EMA%d %s | EMA%d %s",
                                   InpFastEMA, DoubleToString(fv[0], _Digits),
                                   InpSlowEMA, DoubleToString(sv[0], _Digits)));

      double gapPts = MathAbs(fv[0] - sv[0]) / _Point;
      string sig;
      color  sigc = clrSilver;
      if(g_pending == 1)       { sig = StringFormat("信号: 等做多 间距%.0f/%d点", gapPts, InpMinGapPoints); sigc = clrAqua; }
      else if(g_pending == -1) { sig = StringFormat("信号: 等做空 间距%.0f/%d点", gapPts, InpMinGapPoints); sigc = clrAqua; }
      else                     sig = InpUseGapFilter ? StringFormat("信号: 等交叉 (间距过滤%d点)", InpMinGapPoints)
                                                     : "信号: 等交叉 (交叉即反手)";
      ObjectSetString(0, PFX + "SIG", OBJPROP_TEXT, sig);
      ObjectSetInteger(0, PFX + "SIG", OBJPROP_COLOR, sigc);
     }

   // 锚点行：收盘 vs N根前收盘（均线拐头领先信号）
   string anc;
   color  ancc = clrSilver;
   if(!InpUseAnchorExit)
      anc = "锚点出场: 关";
   else if(Bars(_Symbol, PERIOD_CURRENT) < InpAnchorBars + 3)
      anc = "锚点: K线不足";
   else
     {
      double aPrice = iClose(_Symbol, PERIOD_CURRENT, 1 + InpAnchorBars);
      double cPrice = iClose(_Symbol, PERIOD_CURRENT, 1);
      bool above   = (cPrice >= aPrice);
      bool holding = HasPosition(POSITION_TYPE_BUY) || HasPosition(POSITION_TYPE_SELL);
      string st;
      if(!holding)            { st = above ? "收盘在上" : "收盘在下"; ancc = above ? clrLime : clrOrangeRed; }
      else if(!g_anchorArmed) { st = "未武装";                        ancc = clrSilver; }
      else                    { st = "已武装";                        ancc = clrLime; }
      anc = StringFormat("锚点%d: %s (%s)", InpAnchorBars, DoubleToString(aPrice, _Digits), st);
     }
   ObjectSetString(0, PFX + "ANCHOR", OBJPROP_TEXT, anc);
   ObjectSetInteger(0, PFX + "ANCHOR", OBJPROP_COLOR, ancc);

   // 持仓汇总（只统计本EA魔术号）
   double buyLots = 0, sellLots = 0, pnl = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0 || !PositionSelectByTicket(ticket)) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol)  continue;
      if(PositionGetInteger(POSITION_MAGIC) != (long)InpMagic) continue;
      double v = PositionGetDouble(POSITION_VOLUME);
      pnl += PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);
      if(PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY) buyLots += v;
      else                                                       sellLots += v;
     }
   string pos;
   if(buyLots > 0 && sellLots > 0) pos = StringFormat("持仓: 多%.2f/空%.2f 手", buyLots, sellLots);
   else if(buyLots > 0)            pos = StringFormat("持仓: 多单 %.2f 手", buyLots);
   else if(sellLots > 0)           pos = StringFormat("持仓: 空单 %.2f 手", sellLots);
   else                            pos = "持仓: 无";
   ObjectSetString(0, PFX + "POS", OBJPROP_TEXT, pos);

   ObjectSetString(0, PFX + "PNL", OBJPROP_TEXT,
                   StringFormat("浮动盈亏: %.2f %s", pnl, AccountInfoString(ACCOUNT_CURRENCY)));
   ObjectSetInteger(0, PFX + "PNL", OBJPROP_COLOR, pnl >= 0 ? clrLime : clrOrangeRed);

   ObjectSetString(0, PFX + "BTN_PAUSE", OBJPROP_TEXT, g_paused ? "继续交易" : "暂停交易");
   ChartRedraw();
  }

//+------------------------------------------------------------------+
//| 面板按钮点击                                                     |
//+------------------------------------------------------------------+
void OnChartEvent(const int id, const long &lparam, const double &dparam, const string &sparam)
  {
   if(id != CHARTEVENT_OBJECT_CLICK)
      return;
   if(sparam == PFX + "BTN_PAUSE")
     {
      g_paused = !g_paused;
      ObjectSetInteger(0, sparam, OBJPROP_STATE, false);
      UpdatePanel();
     }
   else if(sparam == PFX + "BTN_CLOSE")
     {
      ClosePositions(-1);
      ObjectSetInteger(0, sparam, OBJPROP_STATE, false);
      UpdatePanel();
     }
  }

//+------------------------------------------------------------------+
//| 面板背景                                                         |
//+------------------------------------------------------------------+
void PanelRect(const string name, const int x, const int y, const int w, const int h)
  {
   ObjectCreate(0, name, OBJ_RECTANGLE_LABEL, 0, 0, 0);
   ObjectSetInteger(0, name, OBJPROP_CORNER, CORNER_LEFT_UPPER);
   ObjectSetInteger(0, name, OBJPROP_XDISTANCE, x);
   ObjectSetInteger(0, name, OBJPROP_YDISTANCE, y);
   ObjectSetInteger(0, name, OBJPROP_XSIZE, w);
   ObjectSetInteger(0, name, OBJPROP_YSIZE, h);
   ObjectSetInteger(0, name, OBJPROP_BGCOLOR, C'24,28,38');
   ObjectSetInteger(0, name, OBJPROP_BORDER_TYPE, BORDER_FLAT);
   ObjectSetInteger(0, name, OBJPROP_COLOR, C'70,80,100');
   ObjectSetInteger(0, name, OBJPROP_BACK, false);
   ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
   ObjectSetInteger(0, name, OBJPROP_HIDDEN, true);
  }

//+------------------------------------------------------------------+
//| 面板文字                                                         |
//+------------------------------------------------------------------+
void PanelLabel(const string name, const int x, const int y, const string text,
                const color clr, const int size)
  {
   ObjectCreate(0, name, OBJ_LABEL, 0, 0, 0);
   ObjectSetInteger(0, name, OBJPROP_CORNER, CORNER_LEFT_UPPER);
   ObjectSetInteger(0, name, OBJPROP_ANCHOR, ANCHOR_LEFT_UPPER);
   ObjectSetInteger(0, name, OBJPROP_XDISTANCE, x);
   ObjectSetInteger(0, name, OBJPROP_YDISTANCE, y);
   ObjectSetString(0, name, OBJPROP_TEXT, text);
   ObjectSetString(0, name, OBJPROP_FONT, PANEL_FONT);
   ObjectSetInteger(0, name, OBJPROP_FONTSIZE, size);
   ObjectSetInteger(0, name, OBJPROP_COLOR, clr);
   ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
   ObjectSetInteger(0, name, OBJPROP_HIDDEN, true);
  }

//+------------------------------------------------------------------+
//| 面板按钮                                                         |
//+------------------------------------------------------------------+
void PanelButton(const string name, const int x, const int y, const int w, const int h,
                 const string text, const color bg)
  {
   ObjectCreate(0, name, OBJ_BUTTON, 0, 0, 0);
   ObjectSetInteger(0, name, OBJPROP_CORNER, CORNER_LEFT_UPPER);
   ObjectSetInteger(0, name, OBJPROP_XDISTANCE, x);
   ObjectSetInteger(0, name, OBJPROP_YDISTANCE, y);
   ObjectSetInteger(0, name, OBJPROP_XSIZE, w);
   ObjectSetInteger(0, name, OBJPROP_YSIZE, h);
   ObjectSetString(0, name, OBJPROP_TEXT, text);
   ObjectSetString(0, name, OBJPROP_FONT, PANEL_FONT);
   ObjectSetInteger(0, name, OBJPROP_FONTSIZE, 9);
   ObjectSetInteger(0, name, OBJPROP_BGCOLOR, bg);
   ObjectSetInteger(0, name, OBJPROP_COLOR, clrWhite);
   ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
   ObjectSetInteger(0, name, OBJPROP_HIDDEN, true);
   ObjectSetInteger(0, name, OBJPROP_STATE, false);
  }
//+------------------------------------------------------------------+
