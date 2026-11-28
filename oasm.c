/* ============================================================================
 *  oasm.c  --  Seattle Computer Products 8086 Assembler version 2.44
 *              的 C 语言实现（按 OASM.ASM 的程序逻辑逐段移植）
 *
 *  原程序结构（与本文件函数一一对应）：
 *      BEGIN / LOOP / ASMLIN / NEXLIN      第一遍主循环
 *      NEXTCHR  GETSYM  GETSY  READID      字符与词法扫描
 *      GETLAB   LOOKUP  LOOK   CREATE      标签与标识符二叉排序树
 *      GETOP    GETOP1  GETOP2             操作数
 *      GETVAL   EXPRESSION TERM FACTOR     表达式求值
 *      MROPS    GRP1..GRP23 ALIGN PUT OP   指令编码
 *      PUT GEN GEN1 PUTCD PUTINC           中间码生成
 *      PUTWOR PUTBYT PUTADD PUTCHK         立即数/位移输出
 *      END -> PASS 2: FIXLINE NEXBT FIXUP EMARK SPCFUN
 *      CODBYT ENHEXL WRTHEX LIST OUTLIN     HEX / PRN 输出
 *
 *  移植说明：
 *    - 保留原设计：两遍扫描 + 中间码（每 4 个代码字节前插 1 个定位标志字节）
 *      + 从高地址向下生长的二叉符号树 + 前向引用第二遍回填。
 *    - 去掉 DOS 的 FCB / INT 33 调用，改为标准 C 文件接口与命令行参数。
 *    - 原程序大量使用 8086 寄存器做隐式数据传递（AL/AH/DX/CH/CL/BH/BL），
 *      这里用同名的静态全局变量或显式结构体模拟，便于与汇编逐条对照。
 *      需要对照时请看每个函数上方的 "原: xxxx-xxxx 行" 注释。
 *
 *  编译： gcc -O2 -std=c99 -o oasm oasm.c
 *  用法： oasm [-c][-h][-x][-l][-s] file.asm
 *          -c  输出 .COM（裸二进制，默认）
 *          -h  额外输出 .HEX（Intel HEX）
 *          -x  不输出 .COM（与 -h 搭配即只出 HEX）
 *          -l  不生成 .PRN 清单文件
 *          -s  输出符号表（相当于源文件名扩展第 1 字符 = 'S'）
 *
 *  .COM 输出：第二遍每输出一个目标字节，就按输出地址（HEXADD）存进 64 KB 镜像，
 *             结束时整块写成裸二进制（COM 固定加载到 0x100，低地址空洞补 0）。
 * ==========================================================================*/

/* MSVC：关闭 fopen/sprintf/strncat 等"不安全函数"的 C4996 警告 */
#define _CRT_SECURE_NO_WARNINGS

#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
#include <setjmp.h>

/* ---------------------------- 常量（原 28-62 行） -------------------------*/
/* 符号表每行 5 个符号 */
#define SYMWID      5
/* 源码缓冲 */
#define BUFSIZ_SRC  1024
/* HEX 行缓冲 */
#define HEXBUFSIZ   128
/* 回车 */
#define EOLCH       13
/* 默认输出地址 */
#define OBJECT      0x100
/* 标识符最大长度 */
#define MAXID       80
/* 符号节点上限 */
#define MAXSYMS     8192
/* 中间码区大小 */
#define CODEMAX     (1 << 20)

/* GETSYM / GETSY 返回的 token 类型（原 46-51 行） */
/* 未定义标识符 */
#define T_UNDEFID   0
/* 常数 */
#define T_CONST     1
/* 8 位寄存器 */
#define T_REG       2
/* 16 位寄存器 */
#define T_XREG      3
/* 段寄存器 */
#define T_SREG      4
/* 操作数尺寸标志 B/W/S/L/T */
#define T_FLAG      5
/* 8087 浮点寄存器 ST(n) */
#define T_FREG      6

/* 8087 指令表信息位（原 54-61 行） */
/* 允许单个 ST 作操作数 */
#define ONEREG      0x40
/* 必须有操作数 */
#define NEEDOP      0x80
#define INTEGER     0x20
#define REAL        0x28
#define EXTENDED    0x10
#define MEMORY      0x18
#define STACKOP     0x10
#define ARITH       0x08

/* ============================== 全局状态 ================================= */

/* ---- 符号表节点（原 CREATE 的节点格式：长度/名字/左链/右链/定义标志/值）----*/
typedef struct {
    uint8_t  len;
    uint8_t  defined;
    uint16_t value;
    int      left;                  /* 更小的标识符 */
    int      right;                 /* 更大的标识符，0 = 无 */
    char     name[MAXID + 2];
} SymNode;

static SymNode syms[MAXSYMS];
static int     symcount = 1;        /* 0 号保留为 NIL */
static int     symbase  = 0;        /* 树根 BASE */

/* ---- 汇编器标量（原 3953-3997 行的 DS 变量） ---- */
static uint16_t pc, oldpc;
static int      labpt;              /* LABPT  当前行标签的节点 */
static int      flagch = -1;        /* FLAG   -1/B/W/S/L/T */
static int      maxflag = 1;        /* MAXFLG */
static uint16_t addr_, alabel_;     /* 内存操作数的常量部分 / 未定义标签 */
static uint16_t dataval, dlabel_;   /* 立即数的常量部分 / 未定义标签 */
static uint16_t conval, undefsym;   /* 表达式结果 */
static uint8_t  lenid;              /* LENID */
static char     ident[MAXID + 2];   /* ID */
static uint8_t  curchr;             /* CHR */
static int      symtok = -1;        /* SYM 当前 token */
static uint8_t  datsiz;             /* DATSIZ  DB=1 DW=0 DM=2 */
static int      exprtype;           /* 表达式的类型字节（原 CH） */
static uint16_t lstre = 0xFFFF;     /* LSTRET 最后一条 RET 的位置 */
static uint16_t retpt = 0;          /* RETPT */
static int      ifflg = 0;          /* IFFLG */
static int      chklab = 0;         /* CHKLAB */

/* ---- 词法/表达式使用的隐式寄存器 ---- */
static uint16_t DX;                 /* 原 DX，供 EXPRESSION/TERM/FACTOR 传递 */
static int      AH;                 /* 原 AH，表达式标志字节 */
static int      g_dl, g_dh;         /* GETOP 返回的附加信息（原 DL/DH） */
static int      g_bx;               /* 原 BX：未定义标签的符号节点号 */

/* ---- 中间码（原 CODE/IY/RELOC/BCOUNT，第一遍写、第二遍读） ---- */
static uint8_t  codebuf[CODEMAX];
static int      codep  = 1;         /* CODE 指向下一个空位（第 0 字节留作首个标志）*/
static int      iy     = 0;         /* IY   当前标志字节位置 */
static uint8_t  reloc  = 0;         /* RELOC 定位位累积 */
static int      bcount = 4;         /* BCOUNT */

/* ---- 输入 ---- */
static uint8_t *srcdata = NULL;
static long     srclen = 0, srcpos = 0;

/* ---- 输出 ---- */
static FILE *lstfp = NULL;          /* .PRN 清单 */
static FILE *hexfp = NULL;          /* .HEX 目标（Intel HEX） */
static FILE *comfp = NULL;          /* .COM 目标（裸二进制，默认输出） */
static uint8_t combuf[0x10000];     /* COM 镜像：按输出地址（HEXADD）直接存放 */
static int  combase = -1;           /* 已写字节的最小地址 */
static int  comtop  = -1;           /* 已写字节的最大地址 */
static int   lst_on = 0;            /* 清单输出开关 */
static int   opt_symtab = 0;        /* 结束时输出符号表 */

/* ---- 第二遍状态 ---- */
static uint16_t lineno;             /* LINE */
static uint16_t hexadd, lastad;     /* HEXADD / LASTAD */
static uint8_t  chksum;             /* CHKSUM */
static int      linflg;             /* LINFLG */
static int      errcnt;             /* ERRCNT */
static int      spc;                /* SPC  特殊项（ORG/PUT/DS） */

/* ---- 第一遍错误处理 ---- */
static jmp_buf  line_jmp;
static int      lineerr;            /* 当前行的错误码（原 AL@ENDLIN） */

/* ---- 消息（原 3933-3942 行） ---- */
static const char *MSG_ERRMES  = "***** ERROR:  ";
static const char *MSG_ERCNTM  = "\r\n\r\nError Count =";
static const char *MSG_SYMSIZE = "\r\nSymbol Table size = ";
static const char *MSG_FRESIZE = "Free space =        ";
static const char *MSG_SYMMES  = "\r\nSymbol Table\r\n\r\n";

/* 错误信息表（原 3898-3931 行） */
static const struct { int code; const char *msg; } errtab[] = {
    {1,   "Register not allowed in immediate value"},
    {2,   "Index or base register must be BP, BX, SI, or DI"},
    {3,   "Only one base register (BX, BP) allowed"},
    {4,   "Only one index register (SI or DI) allowed"},
    {5,   "Only addition allowed on register or undefined label"},
    {6,   "Only one undefined label per expression allowed"},
    {7,   "Illegal digit in hexadecimal number"},
    {8,   "Illegal digit in decimal number"},
    {10,  "Illegal character in label or opcode"},
    {11,  "Label defined twice"},
    {12,  "Opcode not recognized"},
    {20,  "Invalid operand"},
    {21,  "',' and second operand expected"},
    {22,  "Register mismatch"},
    {23,  "Immediate operand not allowed"},
    {24,  "']' expected"},
    {25,  "Two memory operands not allowed"},
    {26,  "Destination must not be immediate value"},
    {27,  "Both operands must not be registers"},
    {28,  "Operand must be segment register"},
    {29,  "First operand must be register"},
    {30,  "Undefined label not allowed"},
    {31,  "Value out of range"},
    {32,  "Missing or illegal operand size flag"},
    {33,  "Must have label on same line"},
    {35,  "Zero-length string illegal"},
    {36,  "ENDIF without IF"},
    {37,  "One-character strings only"},
    {38,  "Illegal expression"},
    {39,  "End of string not found"},
    {100, "Undefined label"},
    {101, "Value out of range (forward)"},
    {0, NULL}
};

/* ============================== 错误与退出 =============================== */

static void asm_error(int code);                /* 原 ERROR / ENDLIN */

/* 原 ERROR（224-226 行）：把错误码交给 ENDLIN，跳到本行末尾 */
static void asm_error(int code)
{
    lineerr = code;
    longjmp(line_jmp, 1);
}

static void fatal(const char *msg)
{
    fprintf(stderr, "%s", msg);
    exit(1);
}

/* 原 ABORT: 内存不够 */
static void out_of_memory(void)
{
    fatal("\r\nInsufficient memory\r\n");
}

/* =============================== 输入 ==================================== */

/* 原 NEXTCHR（228-256 行）：从源码缓冲取一个字符，EOF 返回 1AH */
static void nextchr(void)
{
    if (srcpos >= srclen) {
        curchr = 0x1A;
        return;
    }
    curchr = srcdata[srcpos++];
}

/* ============================ 符号表（二叉排序树） ======================== */

/* 原 LOOK/CPSLP 的语义：按长度+字节序比较 */
static int cmpname(const char *a, int la, const char *b, int lb)
{
    int n = (la < lb) ? la : lb;
    int c = (n > 0) ? memcmp(a, b, (size_t)n) : 0;
    if (c != 0) return c;
    return la - lb;
}

/* 原 CREATE（1128-1181 行）：新建节点，返回节点号 */
static int sym_create(void)
{
    int n;
    if (symcount >= MAXSYMS) out_of_memory();
    if (codep + 16 > CODEMAX) out_of_memory();
    n = symcount++;
    memset(&syms[n], 0, sizeof(SymNode));
    syms[n].len = lenid;
    memcpy(syms[n].name, ident, lenid);
    syms[n].name[lenid] = 0;
    syms[n].defined = 0;
    syms[n].value = 0;
    syms[n].left = syms[n].right = 0;
    return n;
}

/* 原 LOOKUP（1095-1125 行）：查找当前标识符；找不到就插入。
 * 返回节点号；*defp 得到定义标志（1 = 已定义，0 = 未定义）。*/
static int lookup(int *defp)
{
    int n, c;
    if (symbase == 0) {
        n = sym_create();
        symbase = n;
        if (defp) *defp = 0;
        return n;
    }
    n = symbase;
    for (;;) {
        c = cmpname(ident, lenid, syms[n].name, syms[n].len);
        if (c == 0) {
            if (defp) *defp = syms[n].defined;
            return n;
        }
        if (c < 0) {
            if (syms[n].left == 0) {
                int nn = sym_create();
                syms[n].left = nn;
                if (defp) *defp = 0;
                return nn;
            }
            n = syms[n].left;
        } else {
            if (syms[n].right == 0) {
                int nn = sym_create();
                syms[n].right = nn;
                if (defp) *defp = 0;
                return nn;
            }
            n = syms[n].right;
        }
    }
}

/* ============================== 中间码生成 =============================== */
/* 布局： [标志字节][4 个代码字节][标志字节][4 个代码字节] ...
 * 标志字节每 2 位描述一个代码字节：
 *      10 = 字回填（后随 2 字节符号指针 + 2 字节常量）
 *      01 = 字节回填（同上）
 *      00 = 纯代码
 *      11 = 行结束/特殊项（后随 1 字节：错误码，或 F7..FF 的特殊功能码） */

static void putcd(uint8_t b)                    /* 原 PUTCD：只写字节，不涨 PC */
{
    if (codep >= CODEMAX) out_of_memory();
    codebuf[codep++] = b;
}

static void putinc(uint8_t b)                   /* 原 PUTINC = INC PC + PUTCD */
{
    pc++;
    putcd(b);
}

static void gen1(int ch)                        /* 原 GEN1（1577-1597 行） */
{
    reloc = (uint8_t)((reloc << 2) | ((ch >> 6) & 3));
    if (--bcount == 0) {
        bcount = 4;
        codebuf[iy] = reloc;                    /* 回填标志字节 */
        reloc = 0;
        iy = codep;                             /* 下一个标志字节的位置 */
        putcd(0);                               /* 占位（CODE++） */
    }
}

static void gen(uint8_t b, int ch)              /* 原 GEN（1574-1576 行） */
{
    putinc(b);
    gen1(ch);
}

static void putb(uint8_t b)                     /* 原 PUT（1563-1572 行） */
{
    gen(b, 0x00);
}

/* 原 PUTCHK / NOUNDEF / SMPUT 的公共部分：输出 value(+label) */
static void putchk2(uint16_t value, uint16_t label, int width)
{
    if (label != 0) {
        putcd((uint8_t)(label & 0xFF));
        putcd((uint8_t)(label >> 8));
        putinc((uint8_t)(value & 0xFF));
        if (width == 2)
            gen((uint8_t)(value >> 8), 0x80);   /* 字回填 */
        else {
            putcd((uint8_t)(value >> 8));
            gen1(0x40);                         /* 字节回填 */
        }
    } else {
        gen((uint8_t)(value & 0xFF), 0x00);
        if (width == 2)
            gen((uint8_t)(value >> 8), 0x00);
    }
}

static void putwor(void)                        /* 原 PUTWOR */
{
    putchk2(dataval, dlabel_, 2);
}

static void putbyt(void)                        /* 原 PUTBYT */
{
    if (dlabel_ == 0) {
        uint16_t hi = (uint16_t)(dataval >> 8);
        if (hi != 0x00 && hi != 0xFF) asm_error(31);
    }
    putchk2(dataval, dlabel_, 1);
}

/* 原 PUTADD（1674-1698 行）：输出寻址方式字节 + 可选位移 */
static void putadd(uint8_t mode)
{
    int w = 0;

    gen(mode, 0x00);
    if ((mode & 0xC7) == 6)                     /* 直接寻址：16 位位移 */
        w = 2;
    else if ((mode & 0xC0) == 0x00)             /* 间接，无位移 */
        return;
    else if ((mode & 0xC0) == 0xC0)             /* 寄存器到寄存器 */
        return;
    else
        w = 1;                                  /* 8 位位移 */

    putchk2(addr_, alabel_, w);
}

/* ============================== 词法与标签 =============================== */

typedef struct { int type; int info; } Operand;  /* type = token 类型, info = 原 DL */

static Operand getop(void);

/* 原 SCANB（761-770 行）：跳过空格与制表符 */
static int scanb(void)
{
    for (;;) {
        if (curchr == ' ' || curchr == 9) { nextchr(); continue; }
        return curchr;
    }
}

/* 原 READID（867-890 行）：读标识符（数字字母），小写化存入 ID。
 * 返回结束字符，长度存 LENID。 */
static int readid(int al)
{
    int n = 0;
    for (;;) {
        if (n < MAXID) ident[n] = (char)al;
        n++;
        nextchr();
        al = curchr;
        if (al < '0') break;
        {
            int lo = al | 0x20;
            if (lo > 'z') break;                /* 标点 */
            if (lo < 'a' && lo > '9') break;    /* ':' ';' '<' '=' '>' '?' '@' ... */
            al = lo;                            /* 字母统一小写 */
        }
    }
    if (n > MAXID) n = MAXID;
    lenid = (uint8_t)n;
    return al;
}

/* 原 SCANREG：在 4 字符表中定位首字符，编号 = base + (3 - 位置) */
static int scanreg(const char *tab, int c, int base)
{
    int i;
    for (i = 0; i < 4; i++)
        if (tab[i] == c) { g_dl = base + (3 - i); return 1; }
    return 0;
}

static const char REGTAB[] = "bdca";            /* ax bx cx dx / al bl cl dl / ah bh ch dh */
static const char SEGTAB[] = "dsce";            /* es cs ss ds */

/* 原 FPREG（931-957 行）：ST 或 ST(n) */
static int fpreg(void)
{
    Operand o;
    g_dl = 0;
    scanb();
    if (curchr == '(') {
        nextchr();
        o = getop();
        if (o.type != T_CONST) asm_error(20);
        if (dlabel_ != 0) asm_error(30);
        if (dataval > 7) asm_error(31);
        g_dl = dataval;
        if (symtok != ')') asm_error(24);
    }
    g_dh = T_FREG;
    return 1;
}

/* 原 REGCHK（959-1015 行）：识别寄存器，成功返回 1（等价 ZF=1） */
static int regchk(void)
{
    int c0, c1;

    if (lenid == 2 && ident[0] == 's' && ident[1] == 't') return fpreg();
    c0 = (unsigned char)ident[0];
    c1 = (lenid > 1) ? (unsigned char)ident[1] : 0;

    g_dh = T_XREG; g_dl = 0;
    if (c1 == 'x') return scanreg(REGTAB, c0, 0);       /* ax bx cx dx */
    g_dh = T_REG;
    if (c1 == 'l') return scanreg(REGTAB, c0, 0);       /* al bl cl dl */
    g_dl = 4;
    if (c1 == 'h') return scanreg(REGTAB, c0, 4);       /* ah bh ch dh */
    g_dh = T_SREG; g_dl = 0;
    if (c1 == 's') return scanreg(SEGTAB, c0, 0);       /* ds es cs ss */
    g_dh = T_XREG;
    if (c1 == 'p') {                                    /* sp bp */
        g_dl = 4;
        if (c0 == 's') return 1;
        g_dl = 5;
        return (c0 == 'b');
    }
    if (c1 != 'i') return 0;                            /* 不是寄存器 */
    if (c0 == 's') { g_dl = 6; return 1; }              /* si */
    if (c0 == 'd') { g_dl = 7; return 1; }              /* di */
    return 0;
}

/* 原 LOOKRET（1051-1093 行）。为了清晰，这里把 "RET" 直接实现成一个
 * 特殊符号：它的值始终是最近一条 RET 指令的地址（LSTRET）。
 * 原程序用 RETPT 链表做第二遍回填，语义与此等价。 */
static int retnode = 0;                /* 原 RETPT：等待回填的 RET 引用记录 */

static int lookret(void)
{
    int def, node;

    if (lenid == 3 && memcmp(ident, "ret", 3) == 0) {
        /* 原程序对 "RET" 的特殊处理：后向且距离在 -128..127 内时直接给常量，
         * 否则挂到 RETPT 记录上，等真正生成 RET 时回填（第二遍修正）。 */
        if (lstre != 0xFFFF) {
            int dist = (int)(int16_t)(pc - lstre);
            if (dist >= -128 && dist <= 127) {
                DX = lstre;
                g_bx = 0;
                symtok = T_CONST;
                return symtok;
            }
        }
        if (retnode == 0) {
            if (symcount >= MAXSYMS) out_of_memory();
            retnode = symcount++;
            memset(&syms[retnode], 0, sizeof(SymNode));
            syms[retnode].len = 0;
            syms[retnode].defined = 0;
            syms[retnode].value = 0;
        }
        g_bx = retnode;
        DX = 0;
        symtok = T_UNDEFID;
        return symtok;
    }
    node = lookup(&def);
    g_bx = node;                                    /* 原 BX = 节点指针（未定义标签回填用） */
    DX = syms[node].value;
    symtok = def ? T_CONST : T_UNDEFID;
    return symtok;
}

/* 原 794-825 行：解析十进制/十六进制数 */
static int number(int al)
{
    int endch, i, n;
    unsigned val = 0;

    endch = readid(al);
    (void)endch;
    n = lenid;
    if (n > 0 && ident[n - 1] == 'h') {                 /* 十六进制 */
        for (i = 0; i < n - 1; i++) {
            int d = (unsigned char)ident[i];
            if (d >= '0' && d <= '9') d -= '0';
            else if (d >= 'a' && d <= 'f') d = d - 'a' + 10;
            else asm_error(7);
            val = (val << 4) | (unsigned)d;
        }
    } else {                                            /* 十进制 */
        for (i = 0; i < n; i++) {
            int d = (unsigned char)ident[i];
            if (d < '0' || d > '9') asm_error(8);
            val = val * 10u + (unsigned)(d - '0');
        }
    }
    DX = (uint16_t)val;
    symtok = T_CONST;
    return symtok;
}

/* 原 LETTER（892-927 行）：字母开头的标识符 -- 可能是尺寸标志/寄存器/符号 */
static int letter(int al)
{
    int found, i;
    static const char FLGTAB[] = "tlswb";

    readid(al);

    if (lenid == 1) {
        found = -1;
        for (i = 0; i < 5; i++)
            if (FLGTAB[i] == ident[0]) { found = i; break; }
        if (found >= 0) {                               /* 尺寸标志 */
            int fl = 4 - found;                         /* b=0 w=1 s=2 l=3 t=4 */
            if (flagch != -1) asm_error(32);
            flagch = fl;
            g_dl = fl;
            symtok = T_FLAG;
            return symtok;
        }
    } else if (lenid == 2) {
        if (regchk()) {
            symtok = g_dh;
            return symtok;
        }
    }
    return lookret();
}

/* 原 GETSY / GETSYM（735-925 行）：词法扫描器 */
static int getsym(void)
{
    int al = scanb();

    if (al == '$') {                                    /* 当前地址 */
        DX = oldpc;
        symtok = T_CONST;
        nextchr();
        return symtok;
    }
    symtok = al;
    {
        int lo = al | 0x20;
        if (lo > 'z') { nextchr(); return symtok; }     /* 标点 */
        if (lo >= 'a') return letter(lo);               /* 字母（小写化后交给 READID） */
        if (lo > '9') { nextchr(); return symtok; }     /* 标点 */
        if (lo < '0') { nextchr(); return symtok; }     /* 标点 */
        return number(lo);                              /* 数字 */
    }
}

/* 原 GETLET（853-890 行）：行首读取一个标识符（用于标签/操作码）。
 * 返回 0 = 成功，-1 = 本行已结束（EOL/';'）。结束字符放在 *endch。 */
static int getlet(int *endch)
{
    int al = scanb();

    if (al == EOLCH || al == ';') return -1;
    {
        int lo = al | 0x20;
        if (lo < 'a' || lo > 'z') asm_error(10);
        *endch = readid(lo);
    }
    return 0;
}

/* 原 GETLAB（1196-1231 行）。返回 1 = 本行为空/只有注释。 */
static int getlab(void)
{
    int endch;
    int at_col0;

    labpt = 0;
    flagch = -1;
    at_col0 = (curchr >= ' ' + 1);

    if (getlet(&endch) < 0) return 1;                   /* 空行或注释 */
    if (endch == ':') {
        nextchr();
    } else {
        if (!at_col0) return 0;                         /* 缩进 => 这是操作码 */
        /* 顶格且没有冒号：按原程序逻辑仍作为标签处理 */
    }

    /* LABEL: */
    if (!chklab) {
        int def, node = lookup(&def);
        if (def) asm_error(11);                         /* 标签重复定义 */
        syms[node].defined = 1;
        syms[node].value = pc;
        labpt = node;
    }
    if (getlet(&endch) < 0) return 1;                   /* 本行只剩下注释 */
    return 0;
}

/* ============================== 表达式分析 =============================== */
/* 原 EXPRESSION / TERM / FACTOR / STRING / GETVAL。
 * AH 为标志字节（与原文一致）：
 *      bit0  允许基址/变址寄存器（内存引用）
 *      bit1  允许字符串
 *      bit2  前面出现过正负号
 *      bit3  已出现一个未定义标签
 *      bit4  已出现变址寄存器 SI/DI
 *      bit5  变址是 DI
 *      bit6  基址是 BP
 *      bit7  基址是 BX
 * DX 为数值，exprtype（原 CH）为类型字节（-1 = 数值, 0 = 寄存器/未定义）。*/

static int g_exprmode;              /* 原 CH：GETVAL 算出的寻址方式 */

static int term(void);
static int factor(void);

/* 原 EXPRESSION（525-572 行） */
static int expression(void)
{
    int ch = -1;
    uint16_t di = DX;               /* 保存进入时的附加值（当前 token 的值）*/
    uint16_t cur = 0;
    int op;

    DX = 0;
    if (symtok == '+' || symtok == '-') {
        op = symtok;
        AH |= 4;
        getsym();
    } else {
        op = '+';
        DX = di;
    }
    for (;;) {
        int t;
        uint16_t v;

        t = term();
        v = DX;
        ch &= t;
        if (t != 0) {                               /* 有常量部分 */
            if (op == '-') v = (uint16_t)(0u - v);
            cur = (uint16_t)(cur + v);
        } else {                                    /* 寄存器或未定义标签 */
            if (op == '-') asm_error(5);
        }
        DX = cur;
        if (symtok == '+' || symtok == '-') {
            op = symtok;
            AH |= 4;
            getsym();
            continue;
        }
        exprtype = ch;
        return ch;
    }
}

/* 原 TERM（574-615 行）：乘除 */
static int term(void)
{
    int type = factor();
    uint16_t acc = DX;

    for (;;) {
        int save_type = type;
        int op;
        int t2;
        uint16_t v2;

        getsym();
        if (symtok != '*' && symtok != '/') {       /* 原 ENDTERM */
            DX = acc;
            exprtype = save_type;
            return save_type;
        }
        op = symtok;
        if (save_type == 0) asm_error(5);           /* 寄存器不能乘除 */
        getsym();
        t2 = factor();
        if (t2 == 0) asm_error(5);
        v2 = DX;
        if (op == '/') {
            if (v2 == 0) asm_error(0x29);           /* 除以零 */
            acc = (uint16_t)(acc / v2);
        } else {
            acc = (uint16_t)(acc * v2);
        }
        type = -1;
        DX = acc;
    }
}

/* 原 STRING（683-721 行）：单引号/双引号字符串，边解析边输出字节。
 * DATSIZ=0 时按字输出（字符后补 0），否则按字节输出。 */
static void factor_string(void)
{
    int q = symtok;
    int dl = curchr, dh = 0;

    /* 原 ZERLEN：引号后紧跟引号，只有两引号相连才算空串（非法） */
    if (dl == q) {
        nextchr();
        if (curchr != q) asm_error(35);
    }
    /* 原 GETCHR 的第一次调用 */
    {
        int end = 0;
        nextchr();
        if (curchr == q) {
            nextchr();
            if (curchr != q) end = 1;
            else dl = q;                            /* 连续两个引号 = 一个引号字符 */
        }
        if (end) { DX = (uint16_t)dl; exprtype = -1; return; }  /* 单字符常量：不检查标志 */
        if (!(AH & 2)) asm_error(37);               /* 此上下文不允许字符串 */
        if (AH & 4) asm_error(38);                  /* 带正负号的表达式里不允许 */
    }
    for (;;) {                                       /* 原 STRGDAT */
        if (dl == EOLCH) asm_error(39);             /* 字符串没有结束引号 */
        putb((uint8_t)dl);
        if (datsiz == 0) putb((uint8_t)dh);         /* DW：字符后补 0 */
        dl = curchr;
        nextchr();
        if (curchr == q) {                           /* 原 GETCHR */
            nextchr();
            if (curchr != q) break;                  /* 字符串结束 */
            dl = q;
        }
    }
    DX = (uint16_t)dl;                               /* 最后一个字符留给 SAVDAT */
    exprtype = -1;
}

/* 原 FACTOR（617-663 行） */
static int factor(void)
{
    if (symtok == T_CONST) return exprtype = -1;    /* 值在 DX */
    if (symtok == T_UNDEFID) {                      /* UVAL */
        if (AH & 8) asm_error(6);                   /* 表达式里只能有一个未定义标签 */
        AH |= 8;
        undefsym = (uint16_t)g_bx;
        return exprtype = 0;
    }
    if (symtok == '(') {                            /* PAREN */
        getsym();
        expression();
        if (symtok != ')') asm_error(20);
        return exprtype;
    }
    if (symtok == '"' || symtok == '\'') {          /* STRING */
        factor_string();
        return exprtype = -1;
    }
    if (symtok == T_XREG) {                         /* 变址/基址寄存器 */
        int r = g_dl;
        if (!(AH & 1)) asm_error(1);
        switch (r) {
        case 3:                                     /* BX */
            if (AH & 0x80) asm_error(3);
            AH |= 0x80;
            return exprtype = 0;
        case 5:                                     /* BP */
            if (AH & 0x40) asm_error(3);
            AH |= 0x40;
            return exprtype = 0;
        case 6:                                     /* SI */
            if (AH & 0x10) asm_error(4);
            AH |= 0x10;
            return exprtype = 0;
        case 7:                                     /* DI */
            if (AH & 0x10) asm_error(4);
            AH |= 0x10 | 0x20;
            return exprtype = 0;
        default:
            asm_error(2);                           /* 不是 BP/BX/SI/DI */
        }
    }
    asm_error(20);
    return 0;
}

/* 原 GETVAL（473-523 行）：分析表达式并算出 8086 的 R/M 寻址方式。
 * flagbyte: 0 = 立即数，1 = 内存引用（允许基址/变址）。
 * 结果：conval/undefsym，返回寻址方式字节。 */
static int getval(int flagbyte)
{
    int mode;

    AH = flagbyte;
    undefsym = 0;
    expression();
    conval = DX;

    if (AH & 0x10) {                                /* 有变址寄存器 */
        int bx = (AH & 0x80) != 0;
        int bp = (AH & 0x40) != 0;
        int di = (AH & 0x20) != 0;
        if (bx || bp)
            mode = (bp ? 2 : 0) + (di ? 1 : 0);     /* [BX/BX+DI/BP+SI/BP+DI] */
        else
            mode = 4 + (di ? 1 : 0);                /* [SI] / [DI] */
    } else if (AH & 0x80) {
        mode = 7;                                   /* [BX] */
    } else if (AH & 0x40) {
        mode = 6;                                   /* [BP] */
    } else {
        return g_exprmode = 6;                      /* 直接寻址：mod=00, r/m=110 */
    }

    /* MODE：决定位移长度 */
    mode |= 0x80;                                   /* 默认 16 位位移 */
    if (undefsym != 0) return g_exprmode = mode;
    {
        uint16_t c = conval;
        int8_t s8 = (int8_t)(c & 0xFF);
        if ((uint16_t)(int16_t)s8 != c) return g_exprmode = mode;
        mode = (mode & ~0x80) | 0x40;               /* 8 位位移 */
        if (c != 0) return g_exprmode = mode;
        mode &= 7;                                  /* 无位移 */
        if (mode == 6) mode |= 0x40;                /* [BP+0] 需要 8 位位移 0 */
    }
    return g_exprmode = mode;
}

/* =============================== 操作数 ================================= */

static Operand g_op1, g_op2;        /* MROPS 取到的两个操作数（原 BX / DX） */

/* 原 GETOP1（416-470 行）：当前 token 已读，取一个操作数 */
static Operand getop1(void)
{
    Operand r;

    if (symtok == '[') {                            /* MEM：内存引用 */
        getsym();
        getval(1);
        if (symtok != ']') asm_error(24);
        getsym();
        addr_  = conval;
        alabel_ = undefsym;
        r.type = T_UNDEFID;
        r.info = g_exprmode;
        g_dh = T_UNDEFID; g_dl = g_exprmode;
        return r;
    }
    if (symtok == T_FLAG) {                         /* FLG：尺寸标志 */
        if (g_dl > maxflag) asm_error(0x27);
        getsym();
        if (symtok == ',') return getop();          /* 原 JZ GETOP */
        return getop1();
    }
    if (symtok == T_REG || symtok == T_XREG || symtok == T_SREG) {
        r.type = symtok;                            /* NREG */
        r.info = g_dl;
        g_dh = r.type; g_dl = r.info;
        getsym();
        return r;
    }
    /* VAL：必须是立即数 */
    getval(0);
    dataval = conval;
    dlabel_ = undefsym;
    r.type = T_CONST;
    r.info = exprtype;                              /* 原 DL = CH */
    g_dh = T_CONST; g_dl = exprtype;
    return r;
}

/* 原 GETOP（391-415 行） */
static Operand getop(void)
{
    getsym();
    return getop1();
}

/* 原 GETOP2（383-388 行）：逗号后的第二个操作数 */
static Operand getop2(void)
{
    if (symtok != ',') asm_error(0x21);
    return getop();
}

/* 原 RR / RR1（291-305 行）：寄存器到寄存器 */
static void rr_emit(Operand a, Operand b, int ch)
{
    putb((uint8_t)((a.type & 1) | ch));
    putb((uint8_t)(0xC0 | (a.info << 3) | b.info));
}

/* 原 STORE / LOAD（328-374 行）：寄存器 <-> 内存。完成后指令即输出完毕 */
static void store_load(int is_store, Operand a, Operand b, int ch, int cl)
{
    Operand mem, reg;

    if (is_store) {
        if (cl & 4) asm_error(29);                  /* bit2=1 表示不允许向内存 store */
        mem = a; reg = b;
        ch &= ~0x02;                                /* 清方向位 */
    } else {
        mem = b; reg = a;
    }
    if (reg.type == T_UNDEFID) asm_error(25);       /* 两个内存操作数 */
    if (reg.type == T_REG) {                        /* 8 位寄存器 */
        if (!(cl & 1)) asm_error(22);
    }
    /* 累加器直接寻址 A0..A3（原 XRG / NOTAC） */
    if ((uint8_t)((mem.info - 6) | reg.info) == 0 && (cl & 8)) {
        int acc = (ch & 0x02) ^ 0x02;               /* 方向位取反 */
        putb((uint8_t)((reg.type & 1) | acc | 0xA0));
        putchk2(addr_, alabel_, 2);                 /* 只有 16 位地址 */
        return;
    }
    putb((uint8_t)(((reg.type & 1) & cl & 1) | ch));
    putadd((uint8_t)((reg.info << 3) | mem.info));
}

/* 原 SEGCHK（307-326 行）：段寄存器参与的双操作数 */
static void segchk(Operand a, Operand b, int ch, int cl)
{
    if (!(cl & 8)) asm_error(0x16);                 /* 22 */
    ch = 0x8E;                                      /* MOV Sreg,r/m16 */
    if (b.type == T_UNDEFID) { store_load(0, a, b, ch, 0x03); return; }
    if (a.type == T_UNDEFID) { store_load(1, a, b, ch, 0x03); return; }
    if (b.type == T_XREG) { rr_emit(a, b, ch); return; }
    ch = 0x8C;                                      /* MOV r/m16,Sreg */
    {
        Operand t = a; a = b; b = t;
    }
    if (b.type == T_XREG) { rr_emit(a, b, ch); return; }
    asm_error(0x16);
}

/* 原 MROPS（259-381 行）。返回 1 表示"立即数形式"，调用者需要继续输出立即数；
 * 返回 0 表示指令已经完整输出（原程序用丢弃返回地址的技巧直接回到调用者）。*/
static int mrops(int ch, int cl)
{
    Operand a, b;

    a = getop();
    b = getop2();
    g_op1 = a; g_op2 = b;

    if (a.type == T_SREG || b.type == T_SREG) { segchk(a, b, ch, cl); return 0; }
    if (a.type == T_CONST) asm_error(0x1A);         /* 26：目标不能是立即数 */
    if (b.type == T_CONST) return 1;                /* 立即数形式 */
    if (a.type == T_UNDEFID) { store_load(1, a, b, ch, cl); return 0; }
    if (b.type == T_UNDEFID) { store_load(0, a, b, ch, cl); return 0; }
    if (!(cl & 1)) asm_error(0x1B);                 /* 27 */
    if (a.type != b.type) asm_error(0x16);          /* 22 */
    rr_emit(a, b, ch);
    return 0;
}

/* ------------------------- 立即数输出（原 IMM 系列） --------------------- */
/* 原 IMM：输出操作码 8x，返回 modrm 值；*pcl 被更新为新操作码，
 * FINIMM 用它判断立即数宽度（80/82/83 = 字节，81 = 字）。 */
static int imm_calc(int al, int ch, int *pcl, int bl)
{
    *pcl = (al & 1) | *pcl;
    putb((uint8_t)*pcl);
    return (ch & 0x38) | bl;
}

/* 原 FINIMM（1538-1545 行） */
static void finimm(int cl)
{
    if (!(cl & 1)) { putbyt(); return; }
    if (cl == 0x83) { putbyt(); return; }
    putwor();
}

/* 原 STIMM（1547-1551 行）：内存目标的立即数 */
static void st_imm(int ch, int cl)
{
    int m = imm_calc(flagch & 1, ch, &cl, g_op1.info);
    putadd((uint8_t)m);
    finimm(cl);
}

/* 原 IMMED（1527-1545 行）。返回 1 = 调用者继续（寄存器目标），0 = 已完成 */
static int immed(int *pch, int *pcl)
{
    if (g_op1.type == T_UNDEFID) {                  /* 内存目标 */
        st_imm(*pch, *pcl);
        return 0;
    }
    if (g_op1.info == 0) return 1;                  /* AX/AL：用累加器专用操作码 */
    {
        int m = imm_calc(g_op1.type & 1, *pch, pcl, g_op1.info);
        putb((uint8_t)(m | 0xC0));
        finimm(*pcl);                               /* 立即数在这里一次输出完毕 */
    }
    return 0;
}

/* 原 AIMM（1986-1997 行） */
static void aimm(int ch)
{
    int w = g_op1.type & 1;
    putb((uint8_t)(w | ch));
    if (w) putwor(); else putbyt();
}


/* ============================== 指令编码组 =============================== */

static int  nexlin(uint8_t errcode);        /* 原 NEXLIN，见第一遍部分 */
static void pass2(void);
static void savdat(void);
static void do_end(void);
static void do_endif(void);

/* 原 NEWLOC（1852-1859 行）：写 ORG/PUT/DS 特殊项（1 字节功能码 + 2 字节数据）*/
static void newloc(int code, uint16_t val)
{
    putcd((uint8_t)code);
    putcd((uint8_t)(val & 0xFF));
    putcd((uint8_t)(val >> 8));
    gen1(0xC0);
}

/* GRP1: MOV（原 1505-1525 行） */
static void grp1(uint8_t op)
{
    int ch = 0x8A, cl = 0x09;      /* 原 GRP1 硬编码：MOV CX,8A09H */
    (void)op;

    if (!mrops(ch, cl)) return;                     /* 立即数形式 */
    ch = 0x00; cl = 0xC6;                           /* MOV r/m,imm */
    if (g_op1.type == T_UNDEFID) { st_imm(ch, cl); return; }
    if (g_op1.type & 1) {                           /* MOV r16,imm16 */
        putb((uint8_t)(0xB8 | g_op1.info));
        putwor();
    } else {                                        /* MOV r8,imm8 */
        putb((uint8_t)(0xB0 | g_op1.info));
        putbyt();
    }
}

/* GRP2: PUSH（原 1700-1725 行） */
static void grp2(uint8_t op)
{
    Operand o = getop();
    (void)op;
    if (o.type == T_UNDEFID) {                      /* PMEM */
        putb(0xFF);
        putadd((uint8_t)(0x30 | o.info));
        return;
    }
    if (o.type == T_XREG) { putb((uint8_t)(0x50 | o.info)); return; }
    if (o.type == T_SREG) { putb((uint8_t)(0x06 | (o.info << 3))); return; }
    asm_error(20);
}

/* GRP3: XCHG（原 1727-1777 行） */
static void grp3(uint8_t op)
{
    Operand a, b;

    a = getop();
    b = getop2();
    if (a.type == T_SREG || b.type == T_SREG ||
        a.type == T_CONST || b.type == T_CONST) asm_error(22);
    if (a.type == T_UNDEFID || b.type == T_UNDEFID) {   /* EXMEM / EXMEM1 */
        Operand mem, reg;
        if (a.type == T_UNDEFID && b.type == T_UNDEFID) asm_error(22);
        if (a.type == T_UNDEFID) { mem = a; reg = b; } else { mem = b; reg = a; }
        if (reg.type == T_UNDEFID) asm_error(22);
        if (reg.type == T_REG && !(1 & 1)) asm_error(22);
        putb((uint8_t)(0x86 | (reg.type & 1)));     /* 原 NOTAC，无方向位 */
        putadd((uint8_t)((reg.info << 3) | mem.info));
        return;
    }
    if (a.type != b.type) asm_error(22);
    if (a.type != T_XREG) { rr_emit(a, b, op); return; }
    if (a.info == 0) { putb((uint8_t)(0x90 | b.info)); return; }   /* EXACC */
    if (b.info == 0) { putb((uint8_t)(0x90 | a.info)); return; }
    rr_emit(a, b, op);
}

/* GRP4: IN / OUT（原 1779-1798 行） */
static void grp4(uint8_t op)
{
    Operand o = getop();

    if (o.type == T_CONST) { putb(op); putbyt(); return; }
    if (!(o.type == T_XREG && o.info == 2)) asm_error(20);   /* 必须是 DX */
    putb((uint8_t)(op | 0x08));
}

/* GRP5: ORG / DS / EQU / PUT / IF（原 1800-1859 行） */
static void grp5(uint8_t op)
{
    Operand o = getop();

    if (o.type != T_CONST) asm_error(20);
    if (dlabel_ != 0) asm_error(30);
    switch (op) {
    case 0:                                         /* ORG */
        pc = dataval;
        newloc(-2, dataval);
        break;
    case 1:                                         /* DS */
        pc = (uint16_t)(pc + dataval);
        newloc(-4, dataval);
        break;
    case 2:                                         /* EQU */
        if (labpt == 0) asm_error(34);
        syms[labpt].value = dataval;
        break;
    case 3:                                         /* PUT */
        newloc(-3, dataval);
        break;
    default:                                        /* IF */
        if (dataval != 0) {
            ifflg++;
            break;
        }
        /* 条件为假：跳到匹配的 ENDIF */
        chklab++;
        {
            int eof = 0;
            for (;;) {
                eof = nexlin(0);
                if (eof) break;
                nextchr();
                if (curchr == 0x1A) { eof = 1; break; }
                if (getlab()) continue;
                if (lenid == 5 && memcmp(ident, "endif", 5) == 0) {
                    chklab--;
                    if (chklab == 0) break;
                    continue;
                }
                if (lenid == 2 && memcmp(ident, "if", 2) == 0) {
                    chklab++;
                    continue;
                }
            }
            if (eof) do_end();
        }
        break;
    }
}

/* ALIGN（原 1825-1837 行） */
static void do_align(void)
{
    if ((pc & 1) == 0) return;
    pc = (uint16_t)(pc + 1);
    newloc(-4, 1);
}

/* GRP6: LEA / LDS / LES（原 1860-1865 行） */
static void grp6(uint8_t op)
{
    if (mrops(op, 4)) asm_error(23);
}

/* GRP7: ADD/OR/ADC/SBB/AND/SUB/XOR/CMP（原 1866-1883 行） */
static void grp7(uint8_t op)
{
    int ch = op, cl = 1;

    if (!mrops(ch, cl)) return;
    cl = 0x80;
    if (dlabel_ != 0) goto accj;
    {
        uint16_t v = dataval;
        int8_t s8 = (int8_t)(v & 0xFF);
        if ((uint16_t)(int16_t)s8 != v) goto accj;
    }
    cl |= 0x02;                                     /* 可用 83H 形式 */
accj:
    if (!immed(&ch, &cl)) return;
    ch = (ch | 0x04) & ~0x02;
    aimm(ch);
}

/* 单操作数公共部分（原 ONE，1894-1928 行） */
static void one_operand(Operand o, int ch, int cl, int has_short)
{
    if (o.type == T_CONST) asm_error(26);
    if (o.type == T_SREG) asm_error(22);
    if (o.type == T_UNDEFID) {                      /* MOP */
        putb((uint8_t)((flagch & 1) | ch));
        putadd((uint8_t)((cl & 0x38) | o.info));
        return;
    }
    if ((o.type & 1) && has_short) {                /* 短形式 40-4F / 48-4F */
        putb((uint8_t)((cl & 0xF8) | o.info));
        return;
    }
    putb((uint8_t)((o.type & 1) | ch));
    putb((uint8_t)(0xC0 | (cl & 0x38) | o.info));
}

/* GRP8: INC / DEC（原 1884-1887 行） */
static void grp8(uint8_t op)
{
    one_operand(getop(), 0xFE, op, 1);
}

/* GRP9: NOT / NEG（原 1888-1891 行） */
static void grp9(uint8_t op)
{
    one_operand(getop(), 0xF6, op, 0);
}

/* GRP10: MUL / IMUL / DIV / IDIV（原 1929-1950 行） */
static void grp10(uint8_t op)
{
    Operand o1, o2;

    o1 = getop();
    if (o1.info != 0) asm_error(20);                /* 第一操作数必须是 AX/AL */
    if (o1.type != T_XREG && o1.type != T_REG) asm_error(20);
    o2 = getop();
    flagch = o1.type & 1;
    one_operand(o2, 0xF6, op, 0);
}

/* GRP11: AAM / AAD（原 1951-1954 行） */
static void grp11(uint8_t op)
{
    putb(op);
    putb(0x0A);
}

/* GRP12: 移位/循环（原 1955-1976 行） */
static void grp12(uint8_t op)
{
    Operand o1, o2;

    o1 = getop();
    if (symtok != ',') { one_operand(o1, 0xD0, op, 0); return; }
    o2 = getop();
    if (!(o2.type == T_REG && o2.info == 1)) asm_error(20);  /* 必须是 CL */
    one_operand(o1, 0xD2, op, 0);
}

/* GRP13: OR / AND / XOR（原 1977-1985 行） */
static void grp13(uint8_t op)
{
    int ch = op, cl = 1;

    if (!mrops(ch, cl)) return;
    cl = 0x80;
    if (!immed(&ch, &cl)) return;
    ch = (ch | 0x04) & ~0x02;
    aimm(ch);
}

/* GRP14: JMP / CALL（原 2001-2065 行） */
static void grp14(uint8_t op)
{
    Operand o;

    maxflag = 3;                                    /* 允许 "L" */
    o = getop();
    if (o.type == T_CONST) {
        if (symtok == ',') {                        /* 远指针 */
            putb(op);
            putwor();
            {
                Operand o2 = getop();
                if (o2.type != T_CONST) asm_error(20);
            }
            putwor();
            return;
        }
        {
            uint8_t opc = (op == 0xEA) ? 0xE9 : 0xE8;   /* 段内直接跳转 */
            putb(opc);
            dataval = (uint16_t)(dataval - (pc + 2));
            putwor();
        }
        return;
    }
    if (o.type == T_REG || o.type == T_SREG) asm_error(20);
    if (o.type == T_XREG) o.info |= 0xC0;
    putb(0xFF);
    {
        int m = (op & 0x38) | (o.info & 0x0F);
        if (flagch == 3) {                          /* "L"：段间 */
            /* 保留 0x10（/3 或 /5） */
        } else {
            if (flagch != -1) asm_error(39);        /* 非法尺寸标志 */
            m &= ~0x10;                             /* 段内 */
        }
        putadd((uint8_t)m);
    }
}

/* GRP16: RET（原 2067-2132 行） */
static void grp16(uint8_t op)
{
    getsym();
    if (symtok == T_FLAG) {
        if (g_dl != 3) asm_error(39);               /* 只允许 "L" */
        op |= 0x08;                                 /* 段间 RET */
        getsym();
        if (symtok == ',') getsym();
    }
    if (symtok == EOLCH || symtok == ';') {         /* 无操作数 */
        lstre = pc;                                 /* 记录最后一条 RET（原 LSTRET） */
        if (retnode != 0) {                         /* 回填等待中的 RET 引用 */
            syms[retnode].defined = 1;
            syms[retnode].value = pc;
            retnode = 0;
        }
        putb(op);
        return;
    }
    {
        Operand o = getop1();
        if (o.type != T_CONST) asm_error(20);
        putb((uint8_t)(op & 0xFE));
        putwor();
    }
}

/* GRP17: 条件跳转 / LOOP（原 2134-2157 行） */
static void grp17(uint8_t op)
{
    Operand o;

    putb(op);
    o = getop();
    if (o.type != T_CONST) asm_error(20);
    dataval = (uint16_t)(dataval - (pc + 1));       /* 相对位移 */
    putbyt();
    if (dlabel_ != 0) return;
    {
        int8_t s8 = (int8_t)(dataval & 0xFF);
        if ((uint16_t)(int16_t)s8 != dataval) asm_error(31);
    }
}

/* GRP18: INT（原 2158-2176 行） */
static void grp18(uint8_t op)
{
    Operand o = getop();
    (void)op;
    if (o.type != T_CONST) asm_error(20);
    if (dlabel_ == 0 && dataval == 3) { putb(0xCC); return; }   /* INT 3 */
    putb(0xCD);
    putbyt();
}

/* GRP19: ESC（原 2178-2225 行） */
static void grp19(uint8_t op)
{
    Operand o1, o2;
    int b;

    (void)op;
    o1 = getop();
    if (o1.type != T_CONST) asm_error(20);
    if (dlabel_ != 0) asm_error(30);
    if (dataval >= 64) asm_error(31);
    b = (dataval & 7) << 3;
    putb((uint8_t)(0xD8 | (dataval >> 3)));
    o2 = getop2();
    if (o2.type == T_UNDEFID) {                     /* ESCMEM */
        putadd((uint8_t)(b | o2.info));
        return;
    }
    if (o2.type == T_CONST) {                       /* ESCIMM */
        if (dlabel_ != 0) asm_error(30);
        if (dataval >= 8) asm_error(31);
        putb((uint8_t)(b | dataval | 0xC0));
        return;
    }
    asm_error(20);
}

/* GRP20: TEST（原 2227-2234 行） */
static void grp20(uint8_t op)
{
    int ch = op, cl = 1;

    if (!mrops(ch, cl)) return;
    cl = 0xF6;
    if (!immed(&ch, &cl)) return;
    ch = 0xA8;                                      /* 累加器直接形式 */
    aimm(ch);
}

/* GRP21: SEG 前缀（原 2235-2247 行） */
static void grp21(uint8_t op)
{
    Operand o = getop();
    (void)op;
    if (o.type != T_SREG) asm_error(28);
    putb((uint8_t)(0x26 | (o.info << 3)));
}

/* GRP22: POP（原 2248-2262 行） */
static void grp22(uint8_t op)
{
    Operand o = getop();
    (void)op;
    if (o.type == T_UNDEFID) { putb(0x8F); putadd((uint8_t)o.info); return; }
    if (o.type == T_XREG) { putb((uint8_t)(0x58 | o.info)); return; }
    if (o.type == T_SREG) { putb((uint8_t)(0x06 | (o.info << 3))); return; }
    asm_error(20);
}

/* 原 SAVDAT（2283-2287 行） */
static void savdat(void)
{
    if (datsiz == 0) putwor(); else putbyt();
}

/* GRP23: DB / DW / DM（原 2263-2286 行） */
static void grp23(uint8_t op)
{
    datsiz = op;
    for (;;) {
        getsym();
        getval(2);
        dataval = conval;
        dlabel_ = undefsym;
        if (symtok != ',') break;
        savdat();
    }
    if (datsiz == 2) {                              /* DM：标识字符串结束 */
        dataval = (uint16_t)((dataval & 0xFF00) | ((dataval & 0xFF) | 0x80));
    }
    savdat();
}

/* 原 END（2343-2350 行）：写结束标记并进入第二遍 */
static void do_end(void)
{
    int i;
    for (i = 0; i < 4; i++) gen(0xFF, 0xFF);
    pass2();
}

/* 原 ENDIF（2327-2333 行） */
static void do_endif(void)
{
    if (ifflg <= 0) asm_error(36);
    ifflg--;
}

/* ============================== 8087 协处理器 ============================= */

static const int8_t formattab[16] = {           /* 原 FORMATTAB（1489-1503 行） */
    6, 2, (int8_t)0x80, (int8_t)0x80,           /* 普通整数 */
    (int8_t)0x80, 0, 4, (int8_t)0x80,           /* 普通实数 */
    6, 2, 0x2E, (int8_t)0x80,                   /* 扩展整数 */
    (int8_t)0x80, 0, 4, 0x2B                    /* 扩展实数 */
};

/* 原 NOOPS（1433-1446 行） */
static void ndp_noops(int al, int ah)
{
    if ((al & 0xE5) == 0xE4) ah ^= 0x08;        /* FDIV/FSUB 的 "R" 位 */
    putb((uint8_t)((al & 7) | 0xD8));
    putb((uint8_t)ah);
}

typedef struct { const char *sfx; uint8_t len; uint8_t info; uint8_t code; } NdpEntry;
typedef struct { int n; const NdpEntry *e; } NdpGroup;

/* 原 HAVNDP（1366-1487 行） */
static void ndp_emit(int info, int code, int nowait)
{
    int al = info, ah = code;
    Operand o;

    maxflag = 4;
    if (!nowait) putb(0x9B);                    /* WAIT 前缀 */
    if (!(al & 0xF8)) {                         /* 无操作数 */
        ndp_noops(al, ah);
        return;
    }
    if (!(al & 0x78)) {                         /* SPECIALOP（FNOP/FWAIT） */
        int n = al & 7;
        if (n == 0) {                           /* FWAIT */
            if (nowait) asm_error(20);
            return;
        }
        if (!nowait) asm_error(20);             /* "FNOP" 非法 */
        putb(0x9B); putb(0xD9); putb(0xD0);
        return;
    }
    getsym();
    if (symtok == ';' || symtok == EOLCH) {     /* NOOPCHK */
        if (al & NEEDOP) asm_error(20);
        ndp_noops(al, ah);
        return;
    }
    if (symtok == T_FREG) {                     /* 一个 ST 寄存器 */
        int r1 = g_dl;
        if (al & ONEREG) {                      /* 允许单寄存器 */
            ah = (ah & ~7) | r1 | 0xC0;
            getsym();
            ndp_noops(al, ah);
            return;
        }
        if (al & 0x20) asm_error(20);           /* 该操作只接受内存操作数 */
        if (((al & 0x18) == 0) || ((al & 0x18) == 0x18)) asm_error(20);
        getsym();
        if (symtok != ',') asm_error(21);
        getsym();
        if (symtok != T_FREG) asm_error(20);
        {
            int r2 = g_dl;
            al ^= 2;                            /* 翻转 POP 位 */
            al &= ~4;                           /* 方向位复位为 ST(0) */
            if (r1 != 0) {
                if (r2 != 0) asm_error(20);
                al ^= 4;
            } else {
                if (al & 2) asm_error(20);      /* ST(0) 作目标时不能带 POP */
            }
            ah = (ah & ~7) | r1 | 0xC0;
            getsym();
            ndp_noops(al, ah);
        }
        return;
    }
    /* MEMOP：内存操作数 */
    o = getop1();
    if (o.type != T_UNDEFID) asm_error(20);
    if (!(al & 0x20)) {
        if (!(al & 0x08)) asm_error(20);
        if (!(al & 0x10)) goto putmem;          /* 双操作数运算 → 直接输出 */
    }
    /* GETFORMAT：按尺寸标志 B/W/S/L/T 决定内存格式 */
    {
        int cl2 = flagch - 1;
        int m, t;
        if (cl2 < 0) asm_error(32);
        al &= 0xF9;
        m = al;
        t = formattab[((al >> 1) & 0x0C) | cl2];
        if (t & 0x80) asm_error(32);
        ah |= t;
        al = m;
    }
putmem:
    putb((uint8_t)((al & 7) | 0xD8));
    putadd((uint8_t)((ah & 0x38) | o.info));
}

/* 原 NDPOP（1292-1346 行）：8087 助记符查找（定义见文末 8087 表之后） */
static void ndp_handler(void);

/* ============================ 8086 助记符表 ============================== */
/* 表结构与原程序一致：按首字母 × 助记符长度分组，组内线性查找。
 * 每项：后缀（不含首字母）、后缀长度、处理函数、操作码字节。 */

typedef struct { const char *sfx; uint8_t len; void (*fn)(uint8_t); uint8_t code; } OpEntry;
typedef struct { int n; const OpEntry *e; } OpGroup;

static void put_op(uint8_t op)      { putb(op); }
static void align_op(uint8_t op)    { (void)op; do_align(); }
static void end_op(uint8_t op)      { (void)op; do_end(); }
static void endif_op(uint8_t op)    { (void)op; do_endif(); }

#define ES(s, f, c) { s, (uint8_t)(sizeof(s) - 1), f, c }

static const OpEntry A3e[] = {
    ES("dd", grp7, 0x02), ES("nd", grp13, 0x22), ES("dc", grp7, 0x12), ES("aa", put_op, 0x37),
    ES("as", put_op, 0x3F), ES("am", grp11, 0xD4), ES("ad", grp11, 0xD5),
};

static const OpEntry A5e[] = {
    ES("lign", align_op, 0x00),
};

static const OpEntry C3e[] = {
    ES("mp", grp7, 0x3A), ES("lc", put_op, 0xF8), ES("ld", put_op, 0xFC),
    ES("li", put_op, 0xFA), ES("mc", put_op, 0xF5), ES("bw", put_op, 0x98),
    ES("wd", put_op, 0x99),
};

static const OpEntry C4e[] = {
    ES("all", grp14, 0x9A), ES("mpb", put_op, 0xA6), ES("mpw", put_op, 0xA7),
};

static const OpEntry C5e[] = {
    ES("mpsb", put_op, 0xA6), ES("mpsw", put_op, 0xA7),
};

static const OpEntry D2e[] = {
    ES("b", grp23, 1), ES("w", grp23, 0), ES("m", grp23, 2), ES("s", grp5, 1),
    ES("i", put_op, 0xFA),
};

static const OpEntry D3e[] = {
    ES("ec", grp8, 0x49), ES("iv", grp10, 0x30), ES("aa", put_op, 0x27), ES("as", put_op, 0x2F),
};

static const OpEntry D4e[] = {
    ES("own", put_op, 0xFD),
};

static const OpEntry E2e[] = {
    ES("i", put_op, 0xFB),
};

static const OpEntry E3e[] = {
    ES("qu", grp5, 2), ES("sc", grp19, 0xD8), ES("nd", end_op, 0x00),
};

static const OpEntry E5e[] = {
    ES("ndif", endif_op, 0x00),
};

static const OpEntry H3e[] = {
    ES("lt", put_op, 0xF4),
};

static const OpEntry H4e[] = {
    ES("alt", put_op, 0xF4),
};

static const OpEntry I2e[] = {
    ES("n", grp4, 0xE4), ES("f", grp5, 4),
};

static const OpEntry I3e[] = {
    ES("nc", grp8, 0x41), ES("nb", grp4, 0xE4), ES("nw", grp4, 0xE5), ES("nt", grp18, 0xCC),
};

static const OpEntry I4e[] = {
    ES("mul", grp10, 0x28), ES("div", grp10, 0x38), ES("ret", put_op, 0xCF),
    ES("nto", put_op, 0xCE),
};

static const OpEntry J2e[] = {
    ES("p", grp17, 0xEB), ES("z", grp17, 0x74), ES("e", grp17, 0x74), ES("l", grp17, 0x7C),
    ES("b", grp17, 0x72), ES("a", grp17, 0x77), ES("g", grp17, 0x7F), ES("o", grp17, 0x70),
    ES("s", grp17, 0x78), ES("c", grp17, 0x72),
};

static const OpEntry J3e[] = {
    ES("mp", grp14, 0xEA), ES("nz", grp17, 0x75), ES("ne", grp17, 0x75), ES("nl", grp17, 0x7D),
    ES("ge", grp17, 0x7D), ES("nb", grp17, 0x73), ES("ae", grp17, 0x73), ES("nc", grp17, 0x73),
    ES("ng", grp17, 0x7E), ES("le", grp17, 0x7E), ES("na", grp17, 0x76), ES("be", grp17, 0x76),
    ES("pe", grp17, 0x7A), ES("np", grp17, 0x7B), ES("po", grp17, 0x7B), ES("no", grp17, 0x71),
    ES("ns", grp17, 0x79),
};

static const OpEntry J4e[] = {
    ES("mps", grp17, 0xEB), ES("cxz", grp17, 0xE3), ES("nge", grp17, 0x7C),
    ES("nae", grp17, 0x72), ES("nbe", grp17, 0x77), ES("nle", grp17, 0x7F),
};

static const OpEntry L3e[] = {
    ES("ea", grp6, 0x8D), ES("ds", grp6, 0xC5), ES("es", grp6, 0xC4),
};

static const OpEntry L4e[] = {
    ES("oop", grp17, 0xE2), ES("odb", put_op, 0xAC), ES("odw", put_op, 0xAD),
    ES("ahf", put_op, 0x9F), ES("ock", put_op, 0xF0),
};

static const OpEntry L5e[] = {
    ES("oope", grp17, 0xE1), ES("oopz", grp17, 0xE1), ES("odsb", put_op, 0xAC),
    ES("odsw", put_op, 0xAD),
};

static const OpEntry L6e[] = {
    ES("oopne", grp17, 0xE0), ES("oopnz", grp17, 0xE0),
};

static const OpEntry M3e[] = {
    ES("ov", grp1, 0x88), ES("ul", grp10, 0x20),
};

static const OpEntry M4e[] = {
    ES("ovb", put_op, 0xA4), ES("ovw", put_op, 0xA5),
};

static const OpEntry M5e[] = {
    ES("ovsb", put_op, 0xA4), ES("ovsw", put_op, 0xA5),
};

static const OpEntry N3e[] = {
    ES("ot", grp9, 0x10), ES("eg", grp9, 0x18), ES("op", put_op, 0x90),
};

static const OpEntry O2e[] = {
    ES("r", grp13, 0x0A),
};

static const OpEntry O3e[] = {
    ES("ut", grp4, 0xE6), ES("rg", grp5, 0),
};

static const OpEntry O4e[] = {
    ES("utb", grp4, 0xE6), ES("utw", grp4, 0xE7),
};

static const OpEntry P3e[] = {
    ES("op", grp22, 0x8F), ES("ut", grp5, 3),
};

static const OpEntry P4e[] = {
    ES("ush", grp2, 0xFF), ES("opf", put_op, 0x9D),
};

static const OpEntry P5e[] = {
    ES("ushf", put_op, 0x9C),
};

static const OpEntry R3e[] = {
    ES("et", grp16, 0xC3), ES("ep", put_op, 0xF3), ES("ol", grp12, 0x00), ES("or", grp12, 0x08),
    ES("cl", grp12, 0x10), ES("cr", grp12, 0x18),
};

static const OpEntry R4e[] = {
    ES("epz", put_op, 0xF3), ES("epe", put_op, 0xF3),
};

static const OpEntry R5e[] = {
    ES("epnz", put_op, 0xF2), ES("epne", put_op, 0xF2),
};

static const OpEntry S3e[] = {
    ES("ub", grp7, 0x2A), ES("bb", grp7, 0x1A), ES("bc", grp7, 0x1A), ES("tc", put_op, 0xF9),
    ES("td", put_op, 0xFD), ES("ti", put_op, 0xFB), ES("hl", grp12, 0x20),
    ES("hr", grp12, 0x28), ES("al", grp12, 0x20), ES("ar", grp12, 0x38), ES("eg", grp21, 0x26),
};

static const OpEntry S4e[] = {
    ES("cab", put_op, 0xAE), ES("caw", put_op, 0xAF), ES("tob", put_op, 0xAA),
    ES("tow", put_op, 0xAB), ES("ahf", put_op, 0x9E),
};

static const OpEntry S5e[] = {
    ES("casb", put_op, 0xAE), ES("casw", put_op, 0xAF), ES("tosb", put_op, 0xAA),
    ES("tosw", put_op, 0xAB),
};

static const OpEntry T4e[] = {
    ES("est", grp20, 0x84),
};

static const OpEntry U2e[] = {
    ES("p", put_op, 0xFC),
};

static const OpEntry W4e[] = {
    ES("ait", put_op, 0x9B),
};

static const OpEntry X3e[] = {
    ES("or", grp13, 0x32),
};

static const OpEntry X4e[] = {
    ES("chg", grp3, 0x86), ES("lat", put_op, 0xD7),
};


#define G(n) { (int)(sizeof(n) / sizeof(n[0])), n }
static const OpGroup gA3 = G(A3e), gA5 = G(A5e), gC3 = G(C3e), gC4 = G(C4e);
static const OpGroup gC5 = G(C5e), gD2 = G(D2e), gD3 = G(D3e), gD4 = G(D4e);
static const OpGroup gE2 = G(E2e), gE3 = G(E3e), gE5 = G(E5e), gH3 = G(H3e);
static const OpGroup gH4 = G(H4e), gI2 = G(I2e), gI3 = G(I3e), gI4 = G(I4e);
static const OpGroup gJ2 = G(J2e), gJ3 = G(J3e), gJ4 = G(J4e), gL3 = G(L3e);
static const OpGroup gL4 = G(L4e), gL5 = G(L5e), gL6 = G(L6e), gM3 = G(M3e);
static const OpGroup gM4 = G(M4e), gM5 = G(M5e), gN3 = G(N3e), gO2 = G(O2e);
static const OpGroup gO3 = G(O3e), gO4 = G(O4e), gP3 = G(P3e), gP4 = G(P4e);
static const OpGroup gP5 = G(P5e), gR3 = G(R3e), gR4 = G(R4e), gR5 = G(R5e);
static const OpGroup gS3 = G(S3e), gS4 = G(S4e), gS5 = G(S5e), gT4 = G(T4e);
static const OpGroup gU2 = G(U2e), gW4 = G(W4e), gX3 = G(X3e), gX4 = G(X4e);

/* 原 OPTAB（3721-3864 行）：[首字母][长度-2] */
static const OpGroup *const optab[26][5] = {
    /* A */ { NULL, &gA3, NULL, &gA5, NULL },
    /* B */ { NULL, NULL, NULL, NULL, NULL },
    /* C */ { NULL, &gC3, &gC4, &gC5, NULL },
    /* D */ { &gD2, &gD3, &gD4, NULL, NULL },
    /* E */ { &gE2, &gE3, NULL, &gE5, NULL },
    /* F */ { NULL, NULL, NULL, NULL, NULL },
    /* G */ { NULL, NULL, NULL, NULL, NULL },
    /* H */ { NULL, &gH3, &gH4, NULL, NULL },
    /* I */ { &gI2, &gI3, &gI4, NULL, NULL },
    /* J */ { &gJ2, &gJ3, &gJ4, NULL, NULL },
    /* K */ { NULL, NULL, NULL, NULL, NULL },
    /* L */ { NULL, &gL3, &gL4, &gL5, &gL6 },
    /* M */ { NULL, &gM3, &gM4, &gM5, NULL },
    /* N */ { NULL, &gN3, NULL, NULL, NULL },
    /* O */ { &gO2, &gO3, &gO4, NULL, NULL },
    /* P */ { NULL, &gP3, &gP4, &gP5, NULL },
    /* Q */ { NULL, NULL, NULL, NULL, NULL },
    /* R */ { NULL, &gR3, &gR4, &gR5, NULL },
    /* S */ { NULL, &gS3, &gS4, &gS5, NULL },
    /* T */ { NULL, NULL, &gT4, NULL, NULL },
    /* U */ { &gU2, NULL, NULL, NULL, NULL },
    /* V */ { NULL, NULL, NULL, NULL, NULL },
    /* W */ { NULL, NULL, &gW4, NULL, NULL },
    /* X */ { NULL, &gX3, &gX4, NULL, NULL },
    /* Y */ { NULL, NULL, NULL, NULL, NULL },
    /* Z */ { NULL, NULL, NULL, NULL, NULL }
};

/* ------------------------- 8087 助记符表（原 3520-3718 行） --------------- */

static const NdpEntry xm1e[] = { {"xm1", 3, 1, 0xF0} };
static const NdpGroup xm1_group = { 1, xm1e };

static const NdpEntry ndpae[] = {
    {"dd", 2, 6 + ARITH, 0xC1},
    {"ddp", 3, NEEDOP + STACKOP, 0x00},
    {"bs", 2, 1, 0xE1}
};
static const NdpEntry ndpbe[] = {
    {"ld", 2, 7 + NEEDOP + MEMORY, 0x20},
    {"stp", 3, 7 + NEEDOP + MEMORY, 0x30}
};
static const NdpEntry ndpce[] = {
    {"om", 2, ONEREG + REAL, 0xD1},
    {"omp", 3, ONEREG + REAL, 0xD9},
    {"hs", 2, 1, 0xE0},
    {"ompp", 4, 6, 0xD9},
    {"lex", 3, 3, 0xE2}
};
static const NdpEntry ndpde[] = {
    {"iv", 2, 6 + ARITH, 0xF1},
    {"ivp", 3, NEEDOP + STACKOP, 0x30},
    {"ivr", 3, 6 + ARITH, 0xF9},
    {"ivrp", 4, NEEDOP + STACKOP, 0x38},
    {"ecstp", 5, 1, 0xF6},
    {"isi", 3, 3, 0xE1}
};
static const NdpEntry ndpee[] = { {"ni", 2, 3, 0xE0} };
static const NdpEntry ndpfe[] = { {"ree", 3, 5 + NEEDOP + ONEREG, 0x00} };
static const NdpEntry ndpie[] = {
    {"add", 3, 2 + NEEDOP + INTEGER, 0x00},
    {"ld", 2, 3 + NEEDOP + INTEGER + EXTENDED, 0x00},
    {"sub", 3, 2 + NEEDOP + INTEGER, 0x20},
    {"stp", 3, 3 + NEEDOP + INTEGER + EXTENDED, 0x18},
    {"st", 2, 3 + NEEDOP + INTEGER, 0x10},
    {"mul", 3, 2 + NEEDOP + INTEGER, 0x08},
    {"div", 3, 2 + NEEDOP + INTEGER, 0x30},
    {"subr", 4, 2 + NEEDOP + INTEGER, 0x28},
    {"divr", 4, 2 + NEEDOP + INTEGER, 0x38},
    {"com", 3, 2 + NEEDOP + INTEGER, 0x10},
    {"comp", 4, 2 + NEEDOP + INTEGER, 0x18},
    {"ncstp", 5, 1, 0xF7},
    {"nit", 3, 3, 0xE3}
};
static const NdpEntry ndple[] = {
    {"d", 1, 1 + NEEDOP + ONEREG + REAL + EXTENDED, 0x00},
    {"dz", 2, 1, 0xEE},
    {"d1", 2, 1, 0xE8},
    {"dpi", 3, 1, 0xEB},
    {"dl2t", 4, 1, 0xE9},
    {"dl2e", 4, 1, 0xEA},
    {"dlg2", 4, 1, 0xEC},
    {"dln2", 4, 1, 0xED},
    {"dcw", 3, 1 + NEEDOP + MEMORY, 0x28},
    {"denv", 4, 1 + NEEDOP + MEMORY, 0x20}
};
static const NdpEntry ndpme[] = {
    {"ul", 2, 6 + ARITH, 0xC9},
    {"ulp", 3, NEEDOP + STACKOP, 0x08}
};
static const NdpEntry ndpoe[] = { {"p", 1, NEEDOP + 1, 0x00} };
static const NdpEntry ndpne[] = { {"op", 2, 1, 0xD0} };
static const NdpEntry ndppe[] = {
    {"rem", 3, 1, 0xF8},
    {"tan", 3, 1, 0xF2},
    {"atan", 4, 1, 0xF3}
};
static const NdpEntry ndpre[] = {
    {"ndint", 5, 1, 0xFC},
    {"stor", 4, 5 + NEEDOP + MEMORY, 0x20}
};
static const NdpEntry ndpse[] = {
    {"t", 1, 5 + NEEDOP + ONEREG + REAL, 0xD0},
    {"tp", 2, 7 + NEEDOP + ONEREG + REAL + EXTENDED, 0xD8},
    {"ub", 2, 6 + ARITH, 0xE1},
    {"ubp", 3, NEEDOP + STACKOP, 0xE0},
    {"ubr", 3, 6 + ARITH, 0xE9},
    {"ubrp", 4, NEEDOP + STACKOP, 0xE8},
    {"qrt", 3, 1, 0xFA},
    {"cale", 4, 1, 0xFD},
    {"ave", 3, 5 + NEEDOP + MEMORY, 0x30},
    {"tcw", 3, 1 + NEEDOP + MEMORY, 0x38},
    {"tenv", 4, 1 + NEEDOP + MEMORY, 0x30},
    {"tsw", 3, 5 + NEEDOP + MEMORY, 0x38}
};
static const NdpEntry ndpte[] = { {"st", 2, 1, 0xE4} };
static const NdpEntry ndpwe[] = { {"ait", 3, NEEDOP, 0x00} };
static const NdpEntry ndpxe[] = {
    {"ch", 2, 1 + ONEREG, 0xC9},
    {"am", 2, 1, 0xE5},
    {"tract", 5, 1, 0xF4}
};
static const NdpEntry ndpye[] = {
    {"l2x", 3, 1, 0xF1},
    {"l2xp1", 5, 1, 0xF9}
};

#define NG(n) { (int)(sizeof(n) / sizeof(n[0])), n }
static const NdpGroup gA = NG(ndpae), gB = NG(ndpbe), gC = NG(ndpce), gD = NG(ndpde);
static const NdpGroup gE = NG(ndpee), gF = NG(ndpfe), gI = NG(ndpie), gL = NG(ndple);
static const NdpGroup gM = NG(ndpme), gN = NG(ndpne), gO = NG(ndpoe), gP = NG(ndppe);
static const NdpGroup gR = NG(ndpre), gS = NG(ndpse), gT = NG(ndpte), gW = NG(ndpwe);
static const NdpGroup gX = NG(ndpxe), gY = NG(ndpye);

/* 原 NDPTAB（3866-3894 行） */
static const NdpGroup *const ndptab[26] = {
    &gA, &gB, &gC, &gD, &gE, &gF,
    NULL, NULL,                                  /* G H */
    &gI, NULL, NULL,                             /* I J K */
    &gL, &gM, &gN, &gO, &gP,
    NULL,                                        /* Q */
    &gR, &gS, &gT, NULL, NULL,                   /* R S T U V */
    &gW, &gX, &gY, NULL                          /* W X Y Z */
};

/* 原 NDPOP（1292-1346 行）：8087 助记符查找 */
static void ndp_handler(void)
{
    int nowait = 0, p = 1, len2, first;

    maxflag = 4;
    if (lenid > 1 && ident[1] == 'n') { nowait = 1; p = 2; }
    len2 = (int)lenid - p;
    if (len2 < 1 || len2 > 5) asm_error(12);        /* 长度必须 1..5 */
    first = (unsigned char)ident[p];
    {
        const NdpGroup *g = NULL;
        int i;
        if (first == '2') g = &xm1_group;           /* F2XM1 之类 */
        else if (first >= 'a' && first <= 'z') g = ndptab[first - 'a'];
        if (!g) asm_error(12);
        for (i = 0; i < g->n; i++) {
            if (g->e[i].len == (uint8_t)(len2 - 1) &&
                memcmp(ident + p + 1, g->e[i].sfx, (size_t)(len2 - 1)) == 0) {
                ndp_emit(g->e[i].info, g->e[i].code, nowait);
                return;
            }
        }
        asm_error(12);
    }
}

/* =============================== 第一遍 ================================= */

/* 原 ASMLIN（1233-1290 行）：汇编一行 */
static void asmlin(void)
{
    maxflag = 1;
    oldpc = pc;
    if (getlab()) return;                           /* 空行 / 只有注释 */

    {
        int idx = (int)lenid - 2;
        if (idx < 0) asm_error(12);                 /* 助记符太短 */
        if (ident[0] == 'f') { ndp_handler(); return; }
        if (idx >= 5) asm_error(12);                /* 助记符太长 */
        {
            const OpGroup *g = optab[(unsigned char)ident[0] - 'a'][idx];
            int i, sfxlen = (int)lenid - 1;
            if (!g) asm_error(12);
            for (i = 0; i < g->n; i++) {
                if (g->e[i].len == (uint8_t)sfxlen &&
                    memcmp(ident + 1, g->e[i].sfx, (size_t)sfxlen) == 0) {
                    g->e[i].fn(g->e[i].code);
                    return;
                }
            }
            asm_error(12);                          /* 未知操作码 */
        }
    }
}

/* 原 NEXLIN（174-186 行）：写行结束标记并跳到下一行。返回 1 = 文件结束 */
static int nexlin(uint8_t errcode)
{
    putcd(errcode);                                 /* 原 PUTCD 写 AL（错误码） */
    gen1(0xC0);                                     /* 该字节的标志位 = 11（行结束） */
    if (curchr == 10) return 0;
    if (curchr == 0x1A) return 1;
    for (;;) {
        nextchr();
        if (curchr == 10) return 0;
        if (curchr == 0x1A) return 1;
    }
}

/* 原 LOOP（146-172 行）：第一遍主循环 */
static void pass1(void)
{
    for (;;) {
        nextchr();
        if (curchr == 0x1A) break;                  /* 文件结束 */
        symtok = -1;
        lineerr = 0;
        if (setjmp(line_jmp) == 0) {
            asmlin();
            if (symtok == -1) getsym();             /* 行首还没取过 token */
            if (symtok != ';' && symtok != EOLCH && symtok != 0x1A)
                lineerr = 0x14;                     /* 行尾有垃圾 */
        }
        /* ENDLIN：AL = 行错误码 */
        if (nexlin((uint8_t)lineerr)) break;
    }
}

/* @@SECTION_PASS1@@ */

/* =============================== 第二遍 ================================= */
/* 中间码解释器：把第一遍生成的中间码翻译成目标代码，同时产生 HEX 与清单。 */

static uint8_t hexline[256];
static int     hexpnt;
static int     hexdatacount = -1;   /* -1 = 当前没有未完成的记录 */
static int     count;               /* 原 COUNT：本行已输出字节数 */
static int     err;                 /* 原 ERR：第二遍错误 */
static int     lst_echo;            /* 本行是否同时送控制台 */

static int hx(int v) { return (v < 10) ? ('0' + v) : ('A' + v - 10); }

/* 原 LIST（2596-2618 行） */
static void list(int c)
{
    c &= 0x7F;
    if (lst_echo) fputc(c, stderr);
    if (lst_on && lstfp) fputc(c, lstfp);
}

static void list_str(const char *s) { while (*s) list((unsigned char)*s++); }

static void crlf(void) { list('\r'); list('\n'); }

/* 原 OUT10（2554-2573 行）：十进制、5 位、前导零变空格 */
static void out10(uint16_t v)
{
    char b[6];
    int i = 5;
    b[5] = 0;
    do {
        b[--i] = (char)('0' + v % 10);
        v = (uint16_t)(v / 10);
    } while (v != 0);
    while (i > 0) b[--i] = ' ';
    list_str(b);
}

static void phex(uint8_t v) { list(hx(v >> 4)); list(hx(v & 15)); }
static void phexb(uint8_t v) { phex(v); list(' '); }

/* 原 STRTLIN（2587-2595 行） */
static void strtlin(void)
{
    linflg = 0;
    phex((uint8_t)(pc >> 8));
    phexb((uint8_t)pc);
}

/* 原 OUTLIN（2511-2537 行）：输出行号与源码行（每行只输出一次） */
static void outlin(void)
{
    if (linflg) { crlf(); return; }
    linflg = 1;
    lineno++;
    out10(lineno);
    list(' ');
    if (!lst_on) { crlf(); return; }
    for (;;) {                                  /* 从源文件复制一行 */
        nextchr();
        list(curchr);
        if (curchr == 10 || curchr == 0x1A) break;
    }
}

/* 原 REPERR（2810-2839 行） */
static void reperr(int code)
{
    int i;
    if (code == 0) return;
    errcnt++;
    list_str(MSG_ERRMES);
    for (i = 0; errtab[i].code != 0; i++) {
        if (errtab[i].code == code) {
            list_str(errtab[i].msg);
            crlf();
            return;
        }
    }
    phex((uint8_t)code);
    crlf();
}

/* ------------------------------ HEX 输出 -------------------------------- */

static void hex_open_rec(void)
{
    hexline[0] = ':';
    hexline[1] = '0'; hexline[2] = '0';                  /* 长度占位 */
    hexline[3] = (char)hx((hexadd >> 12) & 15);
    hexline[4] = (char)hx((hexadd >> 8) & 15);
    hexline[5] = (char)hx((hexadd >> 4) & 15);
    hexline[6] = (char)hx(hexadd & 15);
    hexline[7] = '0'; hexline[8] = '0';                  /* 类型 00 */
    hexpnt = 9;
    hexdatacount = 0;
    chksum = (uint8_t)((hexadd >> 8) + (hexadd & 0xFF));
}

static void hex_close_rec(void)
{
    uint8_t sum;
    if (hexdatacount < 0) return;
    hexline[1] = (char)hx((hexdatacount >> 4) & 15);
    hexline[2] = (char)hx(hexdatacount & 15);
    sum = (uint8_t)(0u - (unsigned)(chksum + hexdatacount));
    hexline[hexpnt++] = (char)hx(sum >> 4);
    hexline[hexpnt++] = (char)hx(sum & 15);
    hexline[hexpnt++] = '\r';
    hexline[hexpnt++] = '\n';
    if (hexfp) fwrite(hexline, 1, (size_t)hexpnt, hexfp);
    hexdatacount = -1;
}

/* 原 HEXBYT（2890-2905 行） */
static void hex_data(uint8_t b)
{
    hexline[hexpnt++] = (char)hx(b >> 4);
    hexline[hexpnt++] = (char)hx(b & 15);
    chksum = (uint8_t)(chksum + b);
    if (++hexdatacount == 26) hex_close_rec();
}

/* 原 CODBYT（2858-2887 行） */
static void codbyt(uint8_t b)
{
    if (!hexfp) return;
    if (hexdatacount < 0) hex_open_rec();
    else if (hexadd != (uint16_t)(lastad + 1)) {
        hex_close_rec();
        hex_open_rec();
    }
    lastad = hexadd;
    hex_data(b);
}

/* 原 SAVCD（2780-2808 行）：输出一个目标字节 */
static void savcd(uint8_t b)
{
    if (comfp) {                            /* .COM：按地址直接写入镜像 */
        combuf[hexadd] = b;
        if (combase < 0 || (int)hexadd < combase) combase = hexadd;
        if ((int)hexadd > comtop) comtop = hexadd;
    }
    codbyt(b);
    if (++count == 8) {
        count = 1;
        outlin();
        {
            int i;
            for (i = 0; i < 5; i++) list(' ');
        }
    }
    phexb(b);
    pc++;
    hexadd++;
}

/* 原 SPCFUN（2489-2509 行）：处理 ORG / PUT / DS */
static void spcfun(void)
{
    if (spc == -2) {                            /* ORG */
        pc = dataval;
    } else if (spc == -3) {                     /* PUT */
        hexadd = dataval;
    } else if (spc == -4) {                     /* DS */
        pc = (uint16_t)(pc + dataval);
        hexadd = (uint16_t)(hexadd + dataval);
    }
    spc = 0;
}

/* 符号表按树的中序遍历输出（原 NODE，2717-2778 行） */
static void dump_node(int n, int *col)
{
    char buf[128];
    if (n == 0) return;
    dump_node(syms[n].left, col);
    sprintf(buf, "%-8s %04X  ", syms[n].name, (unsigned)syms[n].value);
    list_str(buf);
    if (++(*col) == SYMWID) { *col = 0; crlf(); }
    dump_node(syms[n].right, col);
}

/* 原 FINI（2646-2715 行）：统计信息 + 收尾 */
static void finish(void)
{
    int i, used = 0;

    lst_echo = 1;
    list_str(MSG_ERCNTM);
    out10((uint16_t)errcnt);

    list_str(MSG_SYMSIZE);
    for (i = 1; i < symcount; i++) used += syms[i].len + 8;
    out10((uint16_t)used);

    list_str(MSG_FRESIZE);
    out10((uint16_t)((CODEMAX - codep) > 0xFFFF ? 0xFFFF : (CODEMAX - codep)));
    crlf();

    if (hexfp) {
        if (hexdatacount >= 0) hex_close_rec();
        fputs(":0000000000\r\n", hexfp);        /* 结束记录 */
        fputc(0x1A, hexfp);                     /* EOF 标记 */
        fclose(hexfp);
        hexfp = NULL;
    }

    /* .COM：把按地址缓存的镜像写成裸二进制。
     * COM 程序固定加载到 0x100，因此从 0x100 开始写（低地址空洞补 0）；
     * 若程序用了比 0x100 更低的地址（如 ORG 0），则从最小地址开始写。 */
    if (comfp) {
        int start = (combase >= 0x100) ? 0x100 : (combase >= 0 ? combase : 0x100);
        int len = (comtop >= start) ? (comtop - start + 1) : 0;
        if (len > 0) fwrite(combuf + start, 1, (size_t)len, comfp);
        fclose(comfp);
        comfp = NULL;
    }

    /* 符号表 dump（原 SYMDMP） */
    if (opt_symtab) {
        int col = 0;
        list_str(MSG_SYMMES);
        dump_node(symbase, &col);
        if (col != 0) crlf();
    }

    if (lstfp) { fclose(lstfp); lstfp = NULL; }
    exit(0);
}

/* 原 FIXLINE / NEXBT / FIXUP / EMARK（2370-2510 行）*/
static void pass2(void)
{
    int si = 0;
    int ch = 0;
    uint8_t cl = 0;
    static uint8_t linebytes[1024];

    srcpos = 0;
    pc = 0;
    hexadd = OBJECT;
    lastad = 0;
    lineno = 0;
    errcnt = 0;
    linflg = 0;
    count = 0;
    hexdatacount = -1;

    for (;;) {
        int di = 0;
        int linecode = 0;
        int done = 0;

        spc = 0;
        err = 0;
        count = 0;
        lst_echo = 0;

        for (;;) {                              /* NEXBT */
            int pair;
            if (ch == 0) { cl = codebuf[si++]; ch = 4; }
            pair = (cl >> 6) & 3;
            cl = (uint8_t)(cl << 2);
            ch--;

            if (pair == 0) {                    /* 纯代码 */
                if (di >= (int)sizeof(linebytes)) di = (int)sizeof(linebytes) - 1;
                linebytes[di++] = codebuf[si++];
            } else if (pair == 1 || pair == 2) {    /* 回填 */
                int symptr = codebuf[si] | (codebuf[si + 1] << 8);
                int constv, value;
                si += 2;
                constv = codebuf[si] | (codebuf[si + 1] << 8);
                si += 2;
                if (symptr > 0 && symptr < symcount && syms[symptr].defined)
                    value = (uint16_t)(constv + syms[symptr].value);
                else {
                    err = 100;                  /* 未定义标签 */
                    value = 0;
                }
                if (pair == 2) {                /* 字 */
                    linebytes[di++] = (uint8_t)(value & 0xFF);
                    linebytes[di++] = (uint8_t)(value >> 8);
                } else {                        /* 字节 */
                    int v = (value >= 0x8000) ? (int)value - 0x10000 : (int)value;
                    if (v < -128 || v > 127) {
                        if (v < -32768 || v > 32767) err = 101;
                        else if (di == 1) {     /* 可能是短跳转 */
                            int op0 = linebytes[0];
                            if (op0 == 0xEB || (op0 & 0xFC) == 0xE0 ||
                                (op0 & 0xF0) == 0x70) err = 101;
                        }
                    }
                    linebytes[di++] = (uint8_t)(value & 0xFF);
                }
            } else {                            /* 11：行结束 / 特殊项 */
                int b = codebuf[si++];
                if (b == 0xFF) { done = 1; break; }         /* 结束 */
                if (b > 0xF6) {                             /* 特殊项（-9..-2） */
                    spc = (int)(int8_t)b;
                    dataval = (uint16_t)(codebuf[si] | (codebuf[si + 1] << 8));
                    si += 2;
                    continue;
                }
                linecode = b;                               /* 行错误码 */
                break;
            }
        }
        if (done) break;

        /* EMARK：输出本行 */
        if (linecode || err) lst_echo = 1;
        strtlin();
        {
            int i;
            for (i = 0; i < di; i++) savcd(linebytes[i]);
        }
        {
            int n = 7 - count;
            while (n-- > 0) { list(' '); list(' '); list(' '); }
        }
        outlin();
        reperr(linecode);
        reperr(err);
        if (spc) spcfun();
    }
    finish();
}

/* =============================== 主程序 ================================= */

static uint8_t *read_file(const char *name, long *plen)
{
    FILE *f = fopen(name, "rb");
    uint8_t *buf;
    long n;

    if (!f) return NULL;
    fseek(f, 0, SEEK_END);
    n = ftell(f);
    fseek(f, 0, SEEK_SET);
    buf = (uint8_t *)malloc((size_t)(n > 0 ? n : 1) + 1);
    if (!buf) { fclose(f); return NULL; }
    n = (long)fread(buf, 1, (size_t)n, f);
    fclose(f);
    {
        /* 统一 CRLF：原程序运行在 DOS 文本文件上，这里兼容 LF/CR 换行 */
        uint8_t *dst = (uint8_t *)malloc((size_t)n * 2 + 4);
        long i, j = 0;
        if (!dst) { free(buf); return NULL; }
        for (i = 0; i < n; i++) {
            if (buf[i] == '\r') {
                dst[j++] = '\r';
                if (i + 1 < n && buf[i + 1] == '\n') i++;
                dst[j++] = '\n';
            } else if (buf[i] == '\n') {
                dst[j++] = '\r';
                dst[j++] = '\n';
            } else {
                dst[j++] = buf[i];
            }
        }
        free(buf);
        buf = dst;
        n = j;
    }
    *plen = n;
    return buf;
}

static void make_name(char *dst, size_t sz, const char *src, const char *ext)
{
    const char *dot = strrchr(src, '.');
    const char *slash = strrchr(src, '/');
    size_t n;

    if (dot && (!slash || dot > slash)) n = (size_t)(dot - src);
    else n = strlen(src);
    if (n >= sz - 5) n = sz - 5;
    memcpy(dst, src, n);
    dst[n] = 0;
    strncat(dst, ext, sz - strlen(dst) - 1);
}

int main(int argc, char **argv)
{
    const char *srcname = NULL;
    char hexname[512], lstname[512], comname[512];
    int gen_com = 1, gen_hex = 0, gen_lst = 1;
    int i;

    for (i = 1; i < argc; i++) {
        if (strcmp(argv[i], "-x") == 0) gen_com = 0;      /* 不生成 .COM */
        else if (strcmp(argv[i], "-c") == 0) gen_com = 1; /* 生成 .COM（默认） */
        else if (strcmp(argv[i], "-h") == 0) gen_hex = 1; /* 额外生成 .HEX */
        else if (strcmp(argv[i], "-l") == 0) gen_lst = 0;
        else if (strcmp(argv[i], "-s") == 0) opt_symtab = 1;
        else if (argv[i][0] == '-') {
            fprintf(stderr, "unknown option: %s\n", argv[i]);
            return 1;
        } else srcname = argv[i];
    }
    if (!srcname) {
        fprintf(stderr,
            "Seattle Computer Products 8086 Assembler 2.44 (C port)\n"
            "usage: %s [-c] [-h] [-x] [-l] [-s] file.asm\n"
            "  -c  output .COM  (default)\n"
            "  -h  also output .HEX (Intel HEX)\n"
            "  -x  no .COM output (e.g. use with -h for HEX only)\n"
            "  -l  no listing (PRN) file\n"
            "  -s  dump symbol table\n", argv[0]);
        return 1;
    }

    printf("Seattle Computer Products 8086 Assembler Version 2.44\r\n");
    printf("Copyright 1979-1983 by Seattle Computer Products, Inc.\r\n");
    printf("(C language port)\r\n\r\n");

    srcdata = read_file(srcname, &srclen);
    if (!srcdata) {
        fprintf(stderr, "\r\nFile not found\r\n");
        return 1;
    }

    if (gen_com) {
        make_name(comname, sizeof(comname), srcname, ".COM");
        comfp = fopen(comname, "wb");
        if (!comfp) { fprintf(stderr, "\r\nFile creation error\r\n"); return 1; }
    }
    if (gen_hex) {
        make_name(hexname, sizeof(hexname), srcname, ".HEX");
        hexfp = fopen(hexname, "wb");
        if (!hexfp) { fprintf(stderr, "\r\nFile creation error\r\n"); return 1; }
    }
    if (gen_lst) {
        make_name(lstname, sizeof(lstname), srcname, ".PRN");
        lstfp = fopen(lstname, "wb");
        if (!lstfp) { fprintf(stderr, "\r\nFile creation error\r\n"); return 1; }
        lst_on = 1;
    }

    /* 原 BEGIN 的初始化（125-142 行） */
    srcpos = 0;
    pc = 0;
    oldpc = 0;
    symbase = 0;
    symcount = 1;
    ifflg = 0;
    chklab = 0;
    lstre = 0xFFFF;
    retpt = 0;
    datsiz = 0;
    flagch = -1;
    maxflag = 1;
    bcount = 4;
    reloc = 0;
    codep = 1;
    iy = 0;
    symtok = -1;

    pass1();
    do_end();                                   /* 没有 END 语句时也进入第二遍 */
    return 0;
}
