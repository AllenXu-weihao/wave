// ============================================================
// PLL 封装模块 - 25MHz → 60MHz
// 封装 Gowin_rPLL IP 核，提供简洁的端口接口
// ============================================================

module clk_60m_pll (
    input  wire clkin,   // 25MHz 输入时钟
    output wire clkout    // 60MHz 输出时钟
);

Gowin_rPLL u_Gowin_rPLL (
    .clkin  (clkin),    // 输入 25MHz
    .clkout (clkout)     // 输出 60MHz
);

endmodule
