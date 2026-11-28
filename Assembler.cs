/* ============================================================================
 *  Assembler.cs  --  SCP 8086 Assembler 2.44 的 C# 实现（核心）
 *
 *  与 C 版 oasm.c 一一对应：
 *      Pass1 / AsmLin / NexLin          第一遍主循环
 *      NextChr GetSym ScanB ReadId      字符与词法
 *      GetLab Lookup SymCreate          标签与二叉排序树
 *      GetOp GetOp1 GetOp2              操作数
 *      GetVal Expression Term Factor    表达式
 *      Mrops Grp1..Grp23 Align Put/End  指令编码
 *      Put Gen Gen1 PutCd PutInc        中间码
 *      PutWor PutByt PutAdd PutChk2     立即数/位移
 *      Pass2                            第二遍（回填 + 输出）
 *
 *  C 里的 longjmp 用 AsmException 代替；寄存器式隐式传参用字段模拟。
 * ==========================================================================*/

using System;
using System.IO;
using System.Text;

namespace Oasm
{
    public partial class Assembler
    {
        /* ------------------------------ 常量 ------------------------------ */
        const int SYMWID = 5;              /* 符号表每行 5 个符号 */
        const int HEXBUFSIZ = 128;         /* HEX 行缓冲 */
        const int EOLCH = 13;              /* 回车 */
        const int OBJECT = 0x100;          /* 默认输出地址 */
        const int MAXID = 80;              /* 标识符最大长度 */
        const int MAXSYMS = 8192;          /* 符号节点上限 */
        const int CODEMAX = 1 << 20;       /* 中间码区大小 */

        /* GETSYM 返回的 token 类型 */
        const int T_UNDEFID = 0;
        const int T_CONST = 1;
        const int T_REG = 2;
        const int T_XREG = 3;
        const int T_SREG = 4;
        const int T_FLAG = 5;
        const int T_FREG = 6;

        /* 8087 表信息位 */
        const int ONEREG = 0x40;
        const int NEEDOP = 0x80;
        const int INTEGER = 0x20;
        const int REAL = 0x28;
        const int EXTENDED = 0x10;
        const int MEMORY = 0x18;
        const int STACKOP = 0x10;
        const int ARITH = 0x08;

        /* ------------------------------ 符号表 ----------------------------- */
        struct SymNode
        {
            public int Len;
            public int Defined;
            public int Value;
            public int Left;
            public int Right;
            public string Name;
        }

        SymNode[] syms = new SymNode[MAXSYMS];
        int symcount = 1;                  /* 0 号保留为 NIL */
        int symbase = 0;                   /* 树根 */
        int retnode = 0;                   /* 等待回填的 RET 引用记录 */

        /* ------------------------------ 汇编状态 --------------------------- */
        ushort pc, oldpc;
        int labpt;
        int flagch = -1;
        int maxflag = 1;
        ushort addr_, alabel_, dataval, dlabel_, conval, undefsym;
        int lenid;
        char[] ident = new char[MAXID + 2];
        int curchr;
        int symtok = -1;
        int datsiz;
        int exprtype;
        ushort lstre = 0xFFFF;
        int ifflg, chklab;

        /* 词法/表达式的隐式寄存器 */
        int DX;
        int AH;
        int g_dl, g_dh;
        int g_bx;
        int g_exprmode;

        /* ------------------------------ 中间码 ----------------------------- */
        byte[] codebuf = new byte[CODEMAX];
        int codep = 1;                     /* 第 0 字节预留给第一个标志 */
        int iy = 0;
        int reloc;
        int bcount = 4;

        /* ------------------------------ 输入 ------------------------------- */
        byte[] srcdata;
        int srclen, srcpos;

        /* ------------------------------ 输出 ------------------------------- */
        FileStream lstfp, hexfp, comfp;
        bool lst_on;
        bool lst_echo;
        byte[] combuf = new byte[0x10000];
        int combase = -1, comtop = -1;
        public bool OptSymtab;

        /* ------------------------------ 第二遍 ----------------------------- */
        ushort lineno, hexadd, lastad;
        int linflg, errcnt, spc;
        int count, err;
        byte[] hexline = new byte[256];
        int hexpnt, hexdatacount = -1;
        int chksum;

        struct Operand
        {
            public int Type;               /* token 类型 */
            public int Info;               /* 原 DL */
        }

        Operand g_op1;          /* 原 BX：MROPS 取到的第一操作数 */

        /* ------------------------------ 异常 ------------------------------- */
        sealed class AsmException : Exception
        {
            public readonly int Code;
            public AsmException(int code) { Code = code; }
        }

        void AsmError(int code)
        {
            throw new AsmException(code);
        }

        void Fatal(string msg)
        {
            Console.Error.Write(msg);
            throw new AsmException(-1);
        }

        void OutOfMemory()
        {
            Fatal("\r\nInsufficient memory\r\n");
        }

        /* ------------------------------ 输入 ------------------------------- */
        /* 原 NEXTCHR：EOF 返回 1AH */
        void NextChr()
        {
            curchr = (srcpos < srclen) ? srcdata[srcpos++] : 0x1A;
        }

        /* ------------------------------ 符号树 ----------------------------- */
        string IdentStr()
        {
            return new string(ident, 0, lenid > MAXID ? MAXID : lenid);
        }

        int SymCreate()
        {
            if (symcount >= MAXSYMS) OutOfMemory();
            if (codep + 16 > CODEMAX) OutOfMemory();
            int n = symcount++;
            syms[n].Len = lenid;
            syms[n].Name = IdentStr();
            syms[n].Defined = 0;
            syms[n].Value = 0;
            syms[n].Left = 0;
            syms[n].Right = 0;
            return n;
        }

        /* 原 LOOKUP：找到返回节点号，未找到则插入（defined=0） */
        int Lookup(out bool defined)
        {
            if (symbase == 0)
            {
                int n0 = SymCreate();
                symbase = n0;
                defined = false;
                return n0;
            }
            int n = symbase;
            string key = IdentStr();
            for (;;)
            {
                int c = string.CompareOrdinal(key, syms[n].Name);
                if (c == 0)
                {
                    defined = syms[n].Defined != 0;
                    return n;
                }
                if (c < 0)
                {
                    if (syms[n].Left == 0)
                    {
                        int nn = SymCreate();
                        syms[n].Left = nn;
                        defined = false;
                        return nn;
                    }
                    n = syms[n].Left;
                }
                else
                {
                    if (syms[n].Right == 0)
                    {
                        int nn = SymCreate();
                        syms[n].Right = nn;
                        defined = false;
                        return nn;
                    }
                    n = syms[n].Right;
                }
            }
        }

        /* ------------------------------ 中间码 ----------------------------- */
        void PutCd(byte b)
        {
            if (codep >= CODEMAX) OutOfMemory();
            codebuf[codep++] = b;
        }

        void PutInc(byte b)
        {
            pc++;
            PutCd(b);
        }

        void Gen1(int ch)
        {
            reloc = (reloc << 2) | ((ch >> 6) & 3);
            if (--bcount == 0)
            {
                bcount = 4;
                codebuf[iy] = (byte)reloc;
                reloc = 0;
                iy = codep;
                codep++;
            }
        }

        void Gen(byte b, int ch)
        {
            PutInc(b);
            Gen1(ch);
        }

        void PutB(byte b)
        {
            Gen(b, 0x00);
        }

        void PutChk2(ushort value, ushort label, int width)
        {
            if (label != 0)
            {
                PutCd((byte)(label & 0xFF));
                PutCd((byte)(label >> 8));
                PutInc((byte)(value & 0xFF));
                if (width == 2)
                    Gen((byte)(value >> 8), 0x80);
                else
                {
                    PutCd((byte)(value >> 8));
                    Gen1(0x40);
                }
            }
            else
            {
                Gen((byte)(value & 0xFF), 0x00);
                if (width == 2)
                    Gen((byte)(value >> 8), 0x00);
            }
        }

        void PutWor()
        {
            PutChk2(dataval, dlabel_, 2);
        }

        void PutByt()
        {
            if (dlabel_ == 0)
            {
                int hi = dataval >> 8;
                if (hi != 0x00 && hi != 0xFF) AsmError(31);
            }
            PutChk2(dataval, dlabel_, 1);
        }

        void PutAdd(int mode)
        {
            int w;
            Gen((byte)mode, 0x00);
            if ((mode & 0xC7) == 6) w = 2;
            else if ((mode & 0xC0) == 0x00) return;
            else if ((mode & 0xC0) == 0xC0) return;
            else w = 1;
            PutChk2(addr_, alabel_, w);
        }

        /* ------------------------------ 词法 ------------------------------- */
        int ScanB()
        {
            for (;;)
            {
                if (curchr == ' ' || curchr == 9) { NextChr(); continue; }
                return curchr;
            }
        }

        int ReadId(int al)
        {
            int n = 0;
            for (;;)
            {
                if (n < MAXID) ident[n] = (char)al;
                n++;
                NextChr();
                al = curchr;
                if (al < '0') break;
                int lo = al | 0x20;
                if (lo > 'z') break;
                if (lo < 'a' && lo > '9') break;
                al = lo;
            }
            if (n > MAXID) n = MAXID;
            lenid = n;
            return al;
        }

        static readonly char[] REGTAB = { 'b', 'd', 'c', 'a' };
        static readonly char[] SEGTAB = { 'd', 's', 'c', 'e' };

        int ScanReg(char[] tab, int c, int basev)
        {
            for (int i = 0; i < 4; i++)
                if (tab[i] == c) { g_dl = basev + (3 - i); return 1; }
            return 0;
        }

        /* 原 FPREG：ST 或 ST(n) */
        int FpReg()
        {
            g_dl = 0;
            ScanB();
            if (curchr == '(')
            {
                NextChr();
                Operand o = GetOp();
                if (o.Type != T_CONST) AsmError(20);
                if (dlabel_ != 0) AsmError(30);
                if (dataval > 7) AsmError(31);
                g_dl = dataval;
                if (symtok != ')') AsmError(24);
            }
            g_dh = T_FREG;
            return 1;
        }

        /* 原 REGCHK */
        int RegChk()
        {
            if (lenid == 2 && ident[0] == 's' && ident[1] == 't') return FpReg();
            int c0 = ident[0];
            int c1 = (lenid > 1) ? ident[1] : 0;

            g_dh = T_XREG; g_dl = 0;
            if (c1 == 'x') return ScanReg(REGTAB, c0, 0);
            g_dh = T_REG;
            if (c1 == 'l') return ScanReg(REGTAB, c0, 0);
            g_dl = 4;
            if (c1 == 'h') return ScanReg(REGTAB, c0, 4);
            g_dh = T_SREG; g_dl = 0;
            if (c1 == 's') return ScanReg(SEGTAB, c0, 0);
            g_dh = T_XREG;
            if (c1 == 'p')
            {
                g_dl = 4;
                if (c0 == 's') return 1;
                g_dl = 5;
                return (c0 == 'b') ? 1 : 0;
            }
            if (c1 != 'i') return 0;
            if (c0 == 's') { g_dl = 6; return 1; }
            if (c0 == 'd') { g_dl = 7; return 1; }
            return 0;
        }

        /* 原 LOOKRET：RET 作为操作数的特殊处理 */
        int LookRet()
        {
            if (lenid == 3 && string.CompareOrdinal(IdentStr(), "ret") == 0)
            {
                if (lstre != 0xFFFF)
                {
                    int dist = (short)(ushort)(pc - lstre);
                    if (dist >= -128 && dist <= 127)
                    {
                        DX = lstre;
                        g_bx = 0;
                        symtok = T_CONST;
                        return symtok;
                    }
                }
                if (retnode == 0)
                {
                    if (symcount >= MAXSYMS) OutOfMemory();
                    retnode = symcount++;
                    syms[retnode].Len = 0;
                    syms[retnode].Name = "";
                    syms[retnode].Defined = 0;
                    syms[retnode].Value = 0;
                }
                g_bx = retnode;
                DX = 0;
                symtok = T_UNDEFID;
                return symtok;
            }
            bool def;
            int node = Lookup(out def);
            g_bx = node;
            DX = (ushort)syms[node].Value;
            symtok = def ? T_CONST : T_UNDEFID;
            return symtok;
        }

        int Number(int al)
        {
            ReadId(al);
            int n = lenid;
            uint val = 0;
            if (n > 0 && ident[n - 1] == 'h')
            {
                for (int i = 0; i < n - 1; i++)
                {
                    int d = ident[i];
                    if (d >= '0' && d <= '9') d -= '0';
                    else if (d >= 'a' && d <= 'f') d = d - 'a' + 10;
                    else AsmError(7);
                    val = (val << 4) | (uint)d;
                }
            }
            else
            {
                for (int i = 0; i < n; i++)
                {
                    int d = ident[i];
                    if (d < '0' || d > '9') AsmError(8);
                    val = val * 10u + (uint)(d - '0');
                }
            }
            DX = (ushort)val;
            symtok = T_CONST;
            return symtok;
        }

        /* 原 LETTER：尺寸标志 / 寄存器 / 符号 */
        int Letter(int al)
        {
            ReadId(al);
            if (lenid == 1)
            {
                int found = -1;
                const string FLGTAB = "tlswb";
                for (int i = 0; i < 5; i++)
                    if (FLGTAB[i] == ident[0]) { found = i; break; }
                if (found >= 0)
                {
                    int fl = 4 - found;
                    if (flagch != -1) AsmError(32);
                    flagch = fl;
                    g_dl = fl;
                    symtok = T_FLAG;
                    return symtok;
                }
            }
            else if (lenid == 2)
            {
                if (RegChk() != 0)
                {
                    symtok = g_dh;
                    return symtok;
                }
            }
            return LookRet();
        }

        /* 原 GETSYM */
        int GetSym()
        {
            int al = ScanB();
            if (al == '$')
            {
                DX = oldpc;
                symtok = T_CONST;
                NextChr();
                return symtok;
            }
            symtok = al;
            int lo = al | 0x20;
            if (lo > 'z') { NextChr(); return symtok; }
            if (lo >= 'a') return Letter(lo);
            if (lo > '9') { NextChr(); return symtok; }
            if (lo < '0') { NextChr(); return symtok; }
            return Number(lo);
        }

        /* 原 GETLET：返回 true 表示行结束 */
        bool GetLet(out int endch)
        {
            int al = ScanB();
            endch = 0;
            if (al == EOLCH || al == ';') return true;
            int lo = al | 0x20;
            if (lo < 'a' || lo > 'z') AsmError(10);
            endch = ReadId(lo);
            return false;
        }

        /* 原 GETLAB：返回 true 表示空行 */
        bool GetLab()
        {
            int endch;
            labpt = 0;
            flagch = -1;
            bool atCol0 = (curchr >= ' ' + 1);

            if (GetLet(out endch)) return true;
            if (endch == ':')
            {
                NextChr();
            }
            else
            {
                if (!atCol0) return false;
            }
            if (chklab == 0)
            {
                bool def;
                int node = Lookup(out def);
                if (def) AsmError(11);
                syms[node].Defined = 1;
                syms[node].Value = pc;
                labpt = node;
            }
            if (GetLet(out endch)) return true;
            return false;
        }

        /* ------------------------------ 表达式 ----------------------------- */
        int Expression()
        {
            int ch = -1;
            ushort di = (ushort)DX;
            ushort cur = 0;
            int op;

            DX = 0;
            if (symtok == '+' || symtok == '-')
            {
                op = symtok;
                AH |= 4;
                GetSym();
            }
            else
            {
                op = '+';
                DX = di;
            }
            for (;;)
            {
                int t = Term();
                ushort v = (ushort)DX;
                ch &= t;
                if (t != 0)
                {
                    if (op == '-') v = (ushort)(0u - v);
                    cur = (ushort)(cur + v);
                }
                else
                {
                    if (op == '-') AsmError(5);
                }
                DX = cur;
                if (symtok == '+' || symtok == '-')
                {
                    op = symtok;
                    AH |= 4;
                    GetSym();
                    continue;
                }
                exprtype = ch;
                return ch;
            }
        }

        int Term()
        {
            int type = Factor();
            ushort acc = (ushort)DX;
            for (;;)
            {
                int saveType = type;
                GetSym();
                if (symtok != '*' && symtok != '/')
                {
                    DX = acc;
                    exprtype = saveType;
                    return saveType;
                }
                int op = symtok;
                if (saveType == 0) AsmError(5);
                GetSym();
                int t2 = Factor();
                if (t2 == 0) AsmError(5);
                ushort v2 = (ushort)DX;
                if (op == '/')
                {
                    if (v2 == 0) AsmError(0x29);
                    acc = (ushort)(acc / v2);
                }
                else
                {
                    acc = (ushort)(acc * v2);
                }
                type = -1;
                DX = acc;
            }
        }

        /* 原 STRING：字符串常量，边解析边输出字节 */
        void FactorString()
        {
            int q = symtok;
            int dl = curchr;
            int dh = 0;

            if (dl == q)
            {
                NextChr();
                if (curchr != q) AsmError(35);
            }
            bool end = false;
            NextChr();
            if (curchr == q)
            {
                NextChr();
                if (curchr != q) end = true;
                else dl = q;
            }
            if (end) { DX = (ushort)dl; exprtype = -1; return; }
            if ((AH & 2) == 0) AsmError(37);
            if ((AH & 4) != 0) AsmError(38);

            for (;;)
            {
                if (dl == EOLCH) AsmError(39);
                PutB((byte)dl);
                if (datsiz == 0) PutB((byte)dh);
                dl = curchr;
                NextChr();
                if (curchr == q)
                {
                    NextChr();
                    if (curchr != q) break;
                    dl = q;
                }
            }
            DX = (ushort)dl;
            exprtype = -1;
        }

        int Factor()
        {
            if (symtok == T_CONST) return exprtype = -1;
            if (symtok == T_UNDEFID)
            {
                if ((AH & 8) != 0) AsmError(6);
                AH |= 8;
                undefsym = (ushort)g_bx;
                return exprtype = 0;
            }
            if (symtok == '(')
            {
                GetSym();
                Expression();
                if (symtok != ')') AsmError(20);
                return exprtype;
            }
            if (symtok == '"' || symtok == '\'')
            {
                FactorString();
                return exprtype = -1;
            }
            if (symtok == T_XREG)
            {
                int r = g_dl;
                if ((AH & 1) == 0) AsmError(1);
                switch (r)
                {
                    case 3:
                        if ((AH & 0x80) != 0) AsmError(3);
                        AH |= 0x80;
                        return exprtype = 0;
                    case 5:
                        if ((AH & 0x40) != 0) AsmError(3);
                        AH |= 0x40;
                        return exprtype = 0;
                    case 6:
                        if ((AH & 0x10) != 0) AsmError(4);
                        AH |= 0x10;
                        return exprtype = 0;
                    case 7:
                        if ((AH & 0x10) != 0) AsmError(4);
                        AH |= 0x10 | 0x20;
                        return exprtype = 0;
                    default:
                        AsmError(2);
                        break;
                }
            }
            AsmError(20);
            return 0;
        }

        /* 原 GETVAL：返回寻址方式字节 */
        int GetVal(int flagbyte)
        {
            int mode;
            AH = flagbyte;
            undefsym = 0;
            Expression();
            conval = (ushort)DX;

            if ((AH & 0x10) != 0)
            {
                bool bx = (AH & 0x80) != 0;
                bool bp = (AH & 0x40) != 0;
                bool di = (AH & 0x20) != 0;
                if (bx || bp) mode = (bp ? 2 : 0) + (di ? 1 : 0);
                else mode = 4 + (di ? 1 : 0);
            }
            else if ((AH & 0x80) != 0)
                mode = 7;
            else if ((AH & 0x40) != 0)
                mode = 6;
            else
                return g_exprmode = 6;

            mode |= 0x80;
            if (undefsym != 0) return g_exprmode = mode;
            {
                ushort c = conval;
                short s8 = (sbyte)(c & 0xFF);
                if ((ushort)s8 != c) return g_exprmode = mode;
                mode = (mode & ~0x80) | 0x40;
                if (c != 0) return g_exprmode = mode;
                mode &= 7;
                if (mode == 6) mode |= 0x40;
            }
            return g_exprmode = mode;
        }

        /* ------------------------------ 操作数 ----------------------------- */
        Operand GetOp1()
        {
            Operand r = new Operand();
            if (symtok == '[')
            {
                GetSym();
                GetVal(1);
                if (symtok != ']') AsmError(24);
                GetSym();
                addr_ = conval;
                alabel_ = undefsym;
                r.Type = T_UNDEFID;
                r.Info = g_exprmode;
                g_dh = T_UNDEFID; g_dl = g_exprmode;
                return r;
            }
            if (symtok == T_FLAG)
            {
                if (g_dl > maxflag) AsmError(0x27);
                GetSym();
                if (symtok == ',') return GetOp();
                return GetOp1();
            }
            if (symtok == T_REG || symtok == T_XREG || symtok == T_SREG)
            {
                r.Type = symtok;
                r.Info = g_dl;
                g_dh = r.Type; g_dl = r.Info;
                GetSym();
                return r;
            }
            GetVal(0);
            dataval = conval;
            dlabel_ = undefsym;
            r.Type = T_CONST;
            r.Info = exprtype;
            g_dh = T_CONST; g_dl = exprtype;
            return r;
        }

        Operand GetOp()
        {
            GetSym();
            return GetOp1();
        }

        Operand GetOp2()
        {
            if (symtok != ',') AsmError(0x21);
            return GetOp();
        }

        /* ------------------------------ 指令编码 --------------------------- */
        void RrEmit(Operand a, Operand b, int ch)
        {
            PutB((byte)((a.Type & 1) | ch));
            PutB((byte)(0xC0 | (a.Info << 3) | b.Info));
        }

        void StoreLoad(bool isStore, Operand a, Operand b, int ch, int cl)
        {
            Operand mem, reg;
            if (isStore)
            {
                if ((cl & 4) != 0) AsmError(29);
                mem = a; reg = b;
                ch &= ~0x02;
            }
            else
            {
                mem = b; reg = a;
            }
            if (reg.Type == T_UNDEFID) AsmError(25);
            if (reg.Type == T_REG && (cl & 1) == 0) AsmError(22);
            if (((mem.Info - 6) | reg.Info) == 0 && (cl & 8) != 0)
            {
                int acc = (ch & 0x02) ^ 0x02;
                PutB((byte)((reg.Type & 1) | acc | 0xA0));
                PutChk2(addr_, alabel_, 2);
                return;
            }
            PutB((byte)(((reg.Type & 1) & cl & 1) | ch));
            PutAdd((reg.Info << 3) | mem.Info);
        }

        void SegChk(Operand a, Operand b, int ch, int cl)
        {
            if ((cl & 8) == 0) AsmError(22);
            ch = 0x8E;
            if (b.Type == T_UNDEFID) { StoreLoad(false, a, b, ch, 0x03); return; }
            if (a.Type == T_UNDEFID) { StoreLoad(true, a, b, ch, 0x03); return; }
            if (b.Type == T_XREG) { RrEmit(a, b, ch); return; }
            ch = 0x8C;
            Operand t = a; a = b; b = t;
            if (b.Type == T_XREG) { RrEmit(a, b, ch); return; }
            AsmError(22);
        }

        /* 返回 true 表示"立即数形式" */
        bool Mrops(int ch, int cl)
        {
            Operand a = GetOp();
            Operand b = GetOp2();
            g_op1 = a;

            if (a.Type == T_SREG || b.Type == T_SREG) { SegChk(a, b, ch, cl); return false; }
            if (a.Type == T_CONST) AsmError(0x1A);
            if (b.Type == T_CONST) return true;
            if (a.Type == T_UNDEFID) { StoreLoad(true, a, b, ch, cl); return false; }
            if (b.Type == T_UNDEFID) { StoreLoad(false, a, b, ch, cl); return false; }
            if ((cl & 1) == 0) AsmError(0x1B);
            if (a.Type != b.Type) AsmError(0x16);
            RrEmit(a, b, ch);
            return false;
        }

        int ImmCalc(int al, int ch, ref int pcl, int bl)
        {
            pcl = (al & 1) | pcl;
            PutB((byte)pcl);
            return (ch & 0x38) | bl;
        }

        void FinImm(int cl)
        {
            if ((cl & 1) == 0) { PutByt(); return; }
            if (cl == 0x83) { PutByt(); return; }
            PutWor();
        }

        void StImm(int ch, int cl)
        {
            int m = ImmCalc(flagch & 1, ch, ref cl, g_op1.Info);
            PutAdd(m);
            FinImm(cl);
        }

        /* 返回 true 表示交给 AIMM 输出累加器专用操作码 */
        bool Immed(ref int pch, ref int pcl)
        {
            if (g_op1.Type == T_UNDEFID)
            {
                StImm(pch, pcl);
                return false;
            }
            if (g_op1.Info == 0) return true;
            int m = ImmCalc(g_op1.Type & 1, pch, ref pcl, g_op1.Info);
            PutB((byte)(m | 0xC0));
            FinImm(pcl);
            return false;
        }

        void Aimm(int ch)
        {
            int w = g_op1.Type & 1;
            PutB((byte)(w | ch));
            if (w != 0) PutWor(); else PutByt();
        }

        /* --- GRP1: MOV --- */
        void Grp1(byte op)
        {
            int ch = 0x8A, cl = 0x09;
            if (!Mrops(ch, cl)) return;
            ch = 0x00; cl = 0xC6;
            if (g_op1.Type == T_UNDEFID) { StImm(ch, cl); return; }
            if ((g_op1.Type & 1) != 0) { PutB((byte)(0xB8 | g_op1.Info)); PutWor(); }
            else { PutB((byte)(0xB0 | g_op1.Info)); PutByt(); }
        }

        /* --- GRP2: PUSH --- */
        void Grp2(byte op)
        {
            Operand o = GetOp();
            if (o.Type == T_UNDEFID) { PutB(0xFF); PutAdd(0x30 | o.Info); return; }
            if (o.Type == T_XREG) { PutB((byte)(0x50 | o.Info)); return; }
            if (o.Type == T_SREG) { PutB((byte)(0x06 | (o.Info << 3))); return; }
            AsmError(20);
        }

        /* --- GRP3: XCHG --- */
        void Grp3(byte op)
        {
            Operand a = GetOp();
            Operand b = GetOp2();
            if (a.Type == T_SREG || b.Type == T_SREG || a.Type == T_CONST || b.Type == T_CONST)
                AsmError(22);
            if (a.Type == T_UNDEFID || b.Type == T_UNDEFID)
            {
                Operand mem, reg;
                if (a.Type == T_UNDEFID && b.Type == T_UNDEFID) AsmError(22);
                if (a.Type == T_UNDEFID) { mem = a; reg = b; } else { mem = b; reg = a; }
                if (reg.Type == T_UNDEFID) AsmError(22);
                PutB((byte)(0x86 | (reg.Type & 1)));
                PutAdd((reg.Info << 3) | mem.Info);
                return;
            }
            if (a.Type != b.Type) AsmError(22);
            if (a.Type != T_XREG) { RrEmit(a, b, op); return; }
            if (a.Info == 0) { PutB((byte)(0x90 | b.Info)); return; }
            if (b.Info == 0) { PutB((byte)(0x90 | a.Info)); return; }
            RrEmit(a, b, op);
        }

        /* --- GRP4: IN / OUT --- */
        void Grp4(byte op)
        {
            Operand o = GetOp();
            if (o.Type == T_CONST) { PutB(op); PutByt(); return; }
            if (!(o.Type == T_XREG && o.Info == 2)) AsmError(20);
            PutB((byte)(op | 0x08));
        }

        void NewLoc(int code, ushort val)
        {
            PutCd((byte)code);
            PutCd((byte)(val & 0xFF));
            PutCd((byte)(val >> 8));
            Gen1(0xC0);
        }

        /* --- GRP5: ORG / DS / EQU / PUT / IF --- */
        void Grp5(byte op)
        {
            Operand o = GetOp();
            if (o.Type != T_CONST) AsmError(20);
            if (dlabel_ != 0) AsmError(30);
            switch (op)
            {
                case 0:
                    pc = dataval;
                    NewLoc(-2, dataval);
                    break;
                case 1:
                    pc = (ushort)(pc + dataval);
                    NewLoc(-4, dataval);
                    break;
                case 2:
                    if (labpt == 0) AsmError(34);
                    syms[labpt].Value = dataval;
                    break;
                case 3:
                    NewLoc(-3, dataval);
                    break;
                default:
                    if (dataval != 0) { ifflg++; break; }
                    chklab++;
                    {
                        bool eof = false;
                        for (;;)
                        {
                            eof = NexLin(0);
                            if (eof) break;
                            NextChr();
                            if (curchr == 0x1A) { eof = true; break; }
                            if (GetLab()) continue;
                            if (lenid == 5 && string.CompareOrdinal(IdentStr(), "endif") == 0)
                            {
                                chklab--;
                                if (chklab == 0) break;
                                continue;
                            }
                            if (lenid == 2 && string.CompareOrdinal(IdentStr(), "if") == 0)
                            {
                                chklab++;
                                continue;
                            }
                        }
                        if (eof) DoEnd();
                    }
                    break;
            }
        }

        void DoAlign()
        {
            if ((pc & 1) == 0) return;
            pc = (ushort)(pc + 1);
            NewLoc(-4, 1);
        }

        /* --- GRP6: LEA / LDS / LES --- */
        void Grp6(byte op)
        {
            if (Mrops(op, 4)) AsmError(23);
        }

        /* --- GRP7: ADD/OR/ADC/SBB/AND/SUB/XOR/CMP --- */
        void Grp7(byte op)
        {
            int ch = op, cl = 1;
            if (!Mrops(ch, cl)) return;
            cl = 0x80;
            if (dlabel_ != 0) goto accj;
            {
                ushort v = dataval;
                short s8 = (sbyte)(v & 0xFF);
                if ((ushort)s8 != v) goto accj;
            }
            cl |= 0x02;
        accj:
            if (!Immed(ref ch, ref cl)) return;
            ch = (ch | 0x04) & ~0x02;
            Aimm(ch);
        }

        void OneOperand(Operand o, int ch, int cl, bool hasShort)
        {
            if (o.Type == T_CONST) AsmError(26);
            if (o.Type == T_SREG) AsmError(22);
            if (o.Type == T_UNDEFID)
            {
                PutB((byte)((flagch & 1) | ch));
                PutAdd((cl & 0x38) | o.Info);
                return;
            }
            if ((o.Type & 1) != 0 && hasShort)
            {
                PutB((byte)((cl & 0xF8) | o.Info));
                return;
            }
            PutB((byte)((o.Type & 1) | ch));
            PutB((byte)(0xC0 | (cl & 0x38) | o.Info));
        }

        void Grp8(byte op)
        {
            OneOperand(GetOp(), 0xFE, op, true);
        }

        void Grp9(byte op)
        {
            OneOperand(GetOp(), 0xF6, op, false);
        }

        void Grp10(byte op)
        {
            Operand o1 = GetOp();
            if (o1.Info != 0) AsmError(20);
            if (o1.Type != T_XREG && o1.Type != T_REG) AsmError(20);
            Operand o2 = GetOp();
            flagch = o1.Type & 1;
            OneOperand(o2, 0xF6, op, false);
        }

        void Grp11(byte op)
        {
            PutB(op);
            PutB(0x0A);
        }

        void Grp12(byte op)
        {
            Operand o1 = GetOp();
            if (symtok != ',') { OneOperand(o1, 0xD0, op, false); return; }
            Operand o2 = GetOp();
            if (!(o2.Type == T_REG && o2.Info == 1)) AsmError(20);
            OneOperand(o1, 0xD2, op, false);
        }

        void Grp13(byte op)
        {
            int ch = op, cl = 1;
            if (!Mrops(ch, cl)) return;
            cl = 0x80;
            if (!Immed(ref ch, ref cl)) return;
            ch = (ch | 0x04) & ~0x02;
            Aimm(ch);
        }

        /* --- GRP14: JMP / CALL --- */
        void Grp14(byte op)
        {
            maxflag = 3;
            Operand o = GetOp();
            if (o.Type == T_CONST)
            {
                if (symtok == ',')
                {
                    PutB(op);
                    PutWor();
                    Operand o2 = GetOp();
                    if (o2.Type != T_CONST) AsmError(20);
                    PutWor();
                    return;
                }
                byte opc = (op == 0xEA) ? (byte)0xE9 : (byte)0xE8;
                PutB(opc);
                dataval = (ushort)(dataval - (pc + 2));
                PutWor();
                return;
            }
            if (o.Type == T_REG || o.Type == T_SREG) AsmError(20);
            if (o.Type == T_XREG) o.Info |= 0xC0;
            PutB(0xFF);
            {
                int m = (op & 0x38) | (o.Info & 0x0F);
                if (flagch == 3)
                {
                    /* 段间 */
                }
                else
                {
                    if (flagch != -1) AsmError(39);
                    m &= ~0x10;
                }
                PutAdd(m);
            }
        }

        /* --- GRP16: RET --- */
        void Grp16(byte op)
        {
            GetSym();
            if (symtok == T_FLAG)
            {
                if (g_dl != 3) AsmError(39);
                op |= 0x08;
                GetSym();
                if (symtok == ',') GetSym();
            }
            if (symtok == EOLCH || symtok == ';')
            {
                lstre = pc;
                if (retnode != 0)
                {
                    syms[retnode].Defined = 1;
                    syms[retnode].Value = pc;
                    retnode = 0;
                }
                PutB(op);
                return;
            }
            {
                Operand o = GetOp1();
                if (o.Type != T_CONST) AsmError(20);
                PutB((byte)(op & 0xFE));
                PutWor();
            }
        }

        /* --- GRP17: 条件跳转 / LOOP --- */
        void Grp17(byte op)
        {
            PutB(op);
            Operand o = GetOp();
            if (o.Type != T_CONST) AsmError(20);
            dataval = (ushort)(dataval - (pc + 1));
            PutByt();
            if (dlabel_ != 0) return;
            {
                short s8 = (sbyte)(dataval & 0xFF);
                if ((ushort)s8 != dataval) AsmError(31);
            }
        }

        /* --- GRP18: INT --- */
        void Grp18(byte op)
        {
            Operand o = GetOp();
            if (o.Type != T_CONST) AsmError(20);
            if (dlabel_ == 0 && dataval == 3) { PutB(0xCC); return; }
            PutB(0xCD);
            PutByt();
        }

        /* --- GRP19: ESC --- */
        void Grp19(byte op)
        {
            Operand o1 = GetOp();
            if (o1.Type != T_CONST) AsmError(20);
            if (dlabel_ != 0) AsmError(30);
            if (dataval >= 64) AsmError(31);
            int b = (dataval & 7) << 3;
            PutB((byte)(0xD8 | (dataval >> 3)));
            Operand o2 = GetOp2();
            if (o2.Type == T_UNDEFID)
            {
                PutAdd(b | o2.Info);
                return;
            }
            if (o2.Type == T_CONST)
            {
                if (dlabel_ != 0) AsmError(30);
                if (dataval >= 8) AsmError(31);
                PutB((byte)(b | dataval | 0xC0));
                return;
            }
            AsmError(20);
        }

        /* --- GRP20: TEST --- */
        void Grp20(byte op)
        {
            int ch = op, cl = 1;
            if (!Mrops(ch, cl)) return;
            cl = 0xF6;
            if (!Immed(ref ch, ref cl)) return;
            ch = 0xA8;
            Aimm(ch);
        }

        /* --- GRP21: SEG 前缀 --- */
        void Grp21(byte op)
        {
            Operand o = GetOp();
            if (o.Type != T_SREG) AsmError(28);
            PutB((byte)(0x26 | (o.Info << 3)));
        }

        /* --- GRP22: POP --- */
        void Grp22(byte op)
        {
            Operand o = GetOp();
            if (o.Type == T_UNDEFID) { PutB(0x8F); PutAdd(o.Info); return; }
            if (o.Type == T_XREG) { PutB((byte)(0x58 | o.Info)); return; }
            if (o.Type == T_SREG) { PutB((byte)(0x06 | (o.Info << 3))); return; }
            AsmError(20);
        }

        void SavDat()
        {
            if (datsiz == 0) PutWor(); else PutByt();
        }

        /* --- GRP23: DB / DW / DM --- */
        void Grp23(byte op)
        {
            datsiz = op;
            for (;;)
            {
                GetSym();
                GetVal(2);
                dataval = conval;
                dlabel_ = undefsym;
                if (symtok != ',') break;
                SavDat();
            }
            if (datsiz == 2)
                dataval = (ushort)((dataval & 0xFF00) | ((dataval & 0xFF) | 0x80));
            SavDat();
        }

        void PutOp(byte op) { PutB(op); }
        void AlignOp(byte op) { DoAlign(); }
        void EndOp(byte op) { DoEnd(); }
        void EndifOp(byte op) { DoEndif(); }

        void DoEndif()
        {
            if (ifflg <= 0) AsmError(36);
            ifflg--;
        }

        static readonly sbyte[] formattab = {
            6, 2, unchecked((sbyte)0x80), unchecked((sbyte)0x80),
            unchecked((sbyte)0x80), 0, 4, unchecked((sbyte)0x80),
            6, 2, 0x2E, unchecked((sbyte)0x80),
            unchecked((sbyte)0x80), 0, 4, 0x2B
        };

        void NdpNoops(int al, int ah)
        {
            if ((al & 0xE5) == 0xE4) ah ^= 0x08;
            PutB((byte)((al & 7) | 0xD8));
            PutB((byte)ah);
        }

        /* 原 HAVNDP */
        void NdpEmit(int info, int code, bool nowait)
        {
            int al = info, ah = code;
            maxflag = 4;
            if (!nowait) PutB(0x9B);
            if ((al & 0xF8) == 0) { NdpNoops(al, ah); return; }
            if ((al & 0x78) == 0)
            {
                int n = al & 7;
                if (n == 0) { if (nowait) AsmError(20); return; }
                if (!nowait) AsmError(20);
                PutB(0x9B); PutB(0xD9); PutB(0xD0);
                return;
            }
            GetSym();
            if (symtok == ';' || symtok == EOLCH)
            {
                if ((al & NEEDOP) != 0) AsmError(20);
                NdpNoops(al, ah);
                return;
            }
            if (symtok == T_FREG)
            {
                int r1 = g_dl;
                if ((al & ONEREG) != 0)
                {
                    ah = (ah & ~7) | r1 | 0xC0;
                    GetSym();
                    NdpNoops(al, ah);
                    return;
                }
                if ((al & 0x20) != 0) AsmError(20);
                if ((al & 0x18) == 0 || (al & 0x18) == 0x18) AsmError(20);
                GetSym();
                if (symtok != ',') AsmError(21);
                GetSym();
                if (symtok != T_FREG) AsmError(20);
                {
                    int r2 = g_dl;
                    al ^= 2;
                    al &= ~4;
                    if (r1 != 0)
                    {
                        if (r2 != 0) AsmError(20);
                        al ^= 4;
                    }
                    else
                    {
                        if ((al & 2) != 0) AsmError(20);
                    }
                    ah = (ah & ~7) | r1 | 0xC0;
                    GetSym();
                    NdpNoops(al, ah);
                }
                return;
            }
            {
                Operand o = GetOp1();
                if (o.Type != T_UNDEFID) AsmError(20);
                if ((al & 0x20) == 0)
                {
                    if ((al & 0x08) == 0) AsmError(20);
                    if ((al & 0x10) == 0)
                    {
                        PutB((byte)((al & 7) | 0xD8));
                        PutAdd((ah & 0x38) | o.Info);
                        return;
                    }
                }
                {
                    int cl2 = flagch - 1;
                    if (cl2 < 0) AsmError(32);
                    al &= 0xF9;
                    int m = al;
                    int t = formattab[((al >> 1) & 0x0C) | cl2];
                    if ((t & 0x80) != 0) AsmError(32);
                    ah |= t;
                    al = m;
                }
                PutB((byte)((al & 7) | 0xD8));
                PutAdd((ah & 0x38) | o.Info);
            }
        }

        /* 原 NDPOP */
        void NdpHandler()
        {
            bool nowait = false;
            int p = 1;
            maxflag = 4;
            if (lenid > 1 && ident[1] == 'n') { nowait = true; p = 2; }
            int len2 = lenid - p;
            if (len2 < 1 || len2 > 5) AsmError(12);
            int first = ident[p];
            NdpGroup g = null;
            if (first == '2') g = new NdpGroup(xm1e);
            else if (first >= 'a' && first <= 'z') g = ndptab[first - 'a'];
            if (g == null) AsmError(12);
            for (int i = 0; i < g.E.Length; i++)
            {
                NdpEntry e = g.E[i];
                if (e.Len == len2 - 1 &&
                    string.CompareOrdinal(IdentStr().Substring(p + 1, len2 - 1), e.Sfx) == 0)
                {
                    NdpEmit(e.Info, e.Code, nowait);
                    return;
                }
            }
            AsmError(12);
        }

        /* ------------------------------ 第一遍 ----------------------------- */
        void AsmLin()
        {
            maxflag = 1;
            oldpc = pc;
            if (GetLab()) return;
            int idx = lenid - 2;
            if (idx < 0) AsmError(12);
            if (ident[0] == 'f') { NdpHandler(); return; }
            if (idx >= 5) AsmError(12);
            OpGroup g = optab[ident[0] - 'a'][idx];
            if (g == null) AsmError(12);
            int sfxlen = lenid - 1;
            for (int i = 0; i < g.E.Length; i++)
            {
                OpEntry e = g.E[i];
                if (e.Len == sfxlen &&
                    string.CompareOrdinal(IdentStr().Substring(1), e.Sfx) == 0)
                {
                    e.Fn(e.Code);
                    return;
                }
            }
            AsmError(12);
        }

        /* 返回 true 表示文件结束 */
        bool NexLin(int errcode)
        {
            PutCd((byte)errcode);
            Gen1(0xC0);
            if (curchr == 10) return false;
            if (curchr == 0x1A) return true;
            for (;;)
            {
                NextChr();
                if (curchr == 10) return false;
                if (curchr == 0x1A) return true;
            }
        }

        int lineerr;

        void Pass1()
        {
            for (;;)
            {
                NextChr();
                if (curchr == 0x1A) break;
                symtok = -1;
                lineerr = 0;
                try
                {
                    AsmLin();
                    if (symtok == -1) GetSym();
                    if (symtok != ';' && symtok != EOLCH && symtok != 0x1A) lineerr = 0x14;
                }
                catch (AsmException e)
                {
                    if (e.Code < 0) throw;
                    lineerr = e.Code;
                }
                if (NexLin(lineerr)) break;
            }
        }

        bool finished;

        void DoEnd()
        {
            if (finished) return;
            finished = true;
            for (int i = 0; i < 4; i++) Gen(0xFF, 0xFF);
            Pass2();
        }

        /* ------------------------------ 输出 ------------------------------- */
        static int Hx(int v) { return (v < 10) ? ('0' + v) : ('A' + v - 10); }

        void List(int c)
        {
            c &= 0x7F;
            if (lst_echo) Console.Error.Write((char)c);
            if (lst_on && lstfp != null) lstfp.WriteByte((byte)c);
        }

        void ListStr(string s)
        {
            for (int i = 0; i < s.Length; i++) List(s[i]);
        }

        void CrLf()
        {
            List('\r');
            List('\n');
        }

        void Out10(int v)
        {
            char[] b = new char[5];
            for (int i = 4; i >= 0; i--)
            {
                b[i] = (char)('0' + v % 10);
                v /= 10;
            }
            int k = 0;
            while (k < 4 && b[k] == '0') { b[k] = ' '; k++; }   /* 个位不做抑制 */
            for (int i = 0; i < 5; i++) List(b[i]);
        }

        void PHex(int v)
        {
            v &= 0xFF;
            List(Hx(v >> 4));
            List(Hx(v & 15));
        }

        void PHexB(int v)
        {
            PHex(v);
            List(' ');
        }

        void StrTLin()
        {
            linflg = 0;
            PHex(pc >> 8);
            PHexB(pc & 0xFF);
        }

        /* 原 OUTLIN：行号 + 源码行（每行只输出一次） */
        void OutLin()
        {
            if (linflg != 0) { CrLf(); return; }
            linflg = 1;
            lineno++;
            Out10(lineno);
            List(' ');
            if (!lst_on) { CrLf(); return; }
            for (;;)
            {
                NextChr();
                List(curchr);
                if (curchr == 10 || curchr == 0x1A) break;
            }
        }

        /* 错误消息表（原 ERRTAB） */
        struct ErrMsg { public int Code; public string Msg; }

        static readonly ErrMsg[] errtab = {
            new ErrMsg { Code = 1,   Msg = "Register not allowed in immediate value" },
            new ErrMsg { Code = 2,   Msg = "Index or base register must be BP, BX, SI, or DI" },
            new ErrMsg { Code = 3,   Msg = "Only one base register (BX, BP) allowed" },
            new ErrMsg { Code = 4,   Msg = "Only one index register (SI or DI) allowed" },
            new ErrMsg { Code = 5,   Msg = "Only addition allowed on register or undefined label" },
            new ErrMsg { Code = 6,   Msg = "Only one undefined label per expression allowed" },
            new ErrMsg { Code = 7,   Msg = "Illegal digit in hexadecimal number" },
            new ErrMsg { Code = 8,   Msg = "Illegal digit in decimal number" },
            new ErrMsg { Code = 10,  Msg = "Illegal character in label or opcode" },
            new ErrMsg { Code = 11,  Msg = "Label defined twice" },
            new ErrMsg { Code = 12,  Msg = "Opcode not recognized" },
            new ErrMsg { Code = 20,  Msg = "Invalid operand" },
            new ErrMsg { Code = 21,  Msg = "',' and second operand expected" },
            new ErrMsg { Code = 22,  Msg = "Register mismatch" },
            new ErrMsg { Code = 23,  Msg = "Immediate operand not allowed" },
            new ErrMsg { Code = 24,  Msg = "']' expected" },
            new ErrMsg { Code = 25,  Msg = "Two memory operands not allowed" },
            new ErrMsg { Code = 26,  Msg = "Destination must not be immediate value" },
            new ErrMsg { Code = 27,  Msg = "Both operands must not be registers" },
            new ErrMsg { Code = 28,  Msg = "Operand must be segment register" },
            new ErrMsg { Code = 29,  Msg = "First operand must be register" },
            new ErrMsg { Code = 30,  Msg = "Undefined label not allowed" },
            new ErrMsg { Code = 31,  Msg = "Value out of range" },
            new ErrMsg { Code = 32,  Msg = "Missing or illegal operand size flag" },
            new ErrMsg { Code = 33,  Msg = "Must have label on same line" },
            new ErrMsg { Code = 35,  Msg = "Zero-length string illegal" },
            new ErrMsg { Code = 36,  Msg = "ENDIF without IF" },
            new ErrMsg { Code = 37,  Msg = "One-character strings only" },
            new ErrMsg { Code = 38,  Msg = "Illegal expression" },
            new ErrMsg { Code = 39,  Msg = "End of string not found" },
            new ErrMsg { Code = 100, Msg = "Undefined label" },
            new ErrMsg { Code = 101, Msg = "Value out of range (forward)" }
        };

        void RepErr(int code)
        {
            if (code == 0) return;
            errcnt++;
            ListStr("***** ERROR:  ");
            for (int i = 0; i < errtab.Length; i++)
            {
                if (errtab[i].Code == code)
                {
                    ListStr(errtab[i].Msg);
                    CrLf();
                    return;
                }
            }
            PHex(code);
            CrLf();
        }

        /* ------------------------------ HEX 记录 ---------------------------- */
        void HexOpenRec()
        {
            hexline[0] = (byte)':';
            hexline[1] = (byte)'0';
            hexline[2] = (byte)'0';
            hexline[3] = (byte)Hx((hexadd >> 12) & 15);
            hexline[4] = (byte)Hx((hexadd >> 8) & 15);
            hexline[5] = (byte)Hx((hexadd >> 4) & 15);
            hexline[6] = (byte)Hx(hexadd & 15);
            hexline[7] = (byte)'0';
            hexline[8] = (byte)'0';
            hexpnt = 9;
            hexdatacount = 0;
            chksum = (hexadd >> 8) + (hexadd & 0xFF);
        }

        void HexCloseRec()
        {
            if (hexdatacount < 0) return;
            int sum = (0 - (chksum + hexdatacount)) & 0xFF;
            hexline[1] = (byte)Hx((hexdatacount >> 4) & 15);
            hexline[2] = (byte)Hx(hexdatacount & 15);
            hexline[hexpnt++] = (byte)Hx(sum >> 4);
            hexline[hexpnt++] = (byte)Hx(sum & 15);
            hexline[hexpnt++] = (byte)'\r';
            hexline[hexpnt++] = (byte)'\n';
            if (hexfp != null) hexfp.Write(hexline, 0, hexpnt);
            hexdatacount = -1;
        }

        void HexData(int b)
        {
            hexline[hexpnt++] = (byte)Hx(b >> 4);
            hexline[hexpnt++] = (byte)Hx(b & 15);
            chksum += b;
            if (++hexdatacount == 26) HexCloseRec();
        }

        void CodByt(byte b)
        {
            if (hexfp == null) return;
            if (hexdatacount < 0) HexOpenRec();
            else if (hexadd != (ushort)(lastad + 1))
            {
                HexCloseRec();
                HexOpenRec();
            }
            lastad = hexadd;
            HexData(b);
        }

        /* 原 SAVCD */
        void SavCd(byte b)
        {
            if (comfp != null)
            {
                combuf[hexadd] = b;
                if (combase < 0 || hexadd < combase) combase = hexadd;
                if (hexadd > comtop) comtop = hexadd;
            }
            CodByt(b);
            count++;
            if (count == 8)
            {
                count = 1;
                OutLin();
                for (int i = 0; i < 5; i++) List(' ');
            }
            PHexB(b);
            pc++;
            hexadd++;
        }

        void SpcFun()
        {
            if (spc == -2) pc = dataval;
            else if (spc == -3) hexadd = dataval;
            else if (spc == -4)
            {
                pc = (ushort)(pc + dataval);
                hexadd = (ushort)(hexadd + dataval);
            }
            spc = 0;
        }

        /* ------------------------------ 第二遍 ----------------------------- */
        void Pass2()
        {
            int si = 0;
            int ch = 0;
            int cl = 0;
            byte[] linebytes = new byte[1024];

            srcpos = 0;
            pc = 0;
            hexadd = OBJECT;
            lastad = 0;
            lineno = 0;
            errcnt = 0;
            linflg = 0;
            count = 0;
            hexdatacount = -1;

            for (;;)
            {
                int di = 0;
                int linecode = 0;
                bool done = false;

                spc = 0;
                err = 0;
                count = 0;
                lst_echo = false;

                for (;;)                         /* NEXBT */
                {
                    int pair;
                    if (ch == 0) { cl = codebuf[si++]; ch = 4; }
                    pair = (cl >> 6) & 3;
                    cl = (cl << 2) & 0xFF;
                    ch--;

                    if (pair == 0)
                    {
                        if (di >= linebytes.Length) di = linebytes.Length - 1;
                        linebytes[di++] = codebuf[si++];
                    }
                    else if (pair == 1 || pair == 2)
                    {
                        int symptr = codebuf[si] | (codebuf[si + 1] << 8);
                        si += 2;
                        int constv = codebuf[si] | (codebuf[si + 1] << 8);
                        si += 2;
                        int value;
                        if (symptr > 0 && symptr < symcount && syms[symptr].Defined != 0)
                            value = (ushort)(constv + syms[symptr].Value);
                        else
                        {
                            err = 100;
                            value = 0;
                        }
                        if (pair == 2)
                        {
                            linebytes[di++] = (byte)(value & 0xFF);
                            linebytes[di++] = (byte)(value >> 8);
                        }
                        else
                        {
                            int v = (value >= 0x8000) ? value - 0x10000 : value;
                            if (v < -128 || v > 127)
                            {
                                if (v < -32768 || v > 32767) err = 101;
                                else if (di == 1)
                                {
                                    int op0 = linebytes[0];
                                    if (op0 == 0xEB || (op0 & 0xFC) == 0xE0 ||
                                        (op0 & 0xF0) == 0x70) err = 101;
                                }
                            }
                            linebytes[di++] = (byte)(value & 0xFF);
                        }
                    }
                    else
                    {
                        int b = codebuf[si++];
                        if (b == 0xFF) { done = true; break; }
                        if (b > 0xF6)
                        {
                            spc = (sbyte)(byte)b;
                            dataval = (ushort)(codebuf[si] | (codebuf[si + 1] << 8));
                            si += 2;
                            continue;
                        }
                        linecode = b;
                        break;
                    }
                }
                if (done) break;

                if (linecode != 0 || err != 0) lst_echo = true;
                StrTLin();
                for (int i = 0; i < di; i++) SavCd(linebytes[i]);
                {
                    int n = 7 - count;
                    while (n-- > 0) { List(' '); List(' '); List(' '); }
                }
                OutLin();
                RepErr(linecode);
                RepErr(err);
                if (spc != 0) SpcFun();
            }
            Finish();
        }

        /* ------------------------------ 收尾 ------------------------------- */
        void DumpNode(int n, ref int col)
        {
            if (n == 0) return;
            DumpNode(syms[n].Left, ref col);
            {
                string line = string.Format("{0,-8} {1:X4}  ", syms[n].Name, syms[n].Value);
                ListStr(line);
            }
            col++;
            if (col == SYMWID) { col = 0; CrLf(); }
            DumpNode(syms[n].Right, ref col);
        }

        void Finish()
        {
            int used = 0;
            lst_echo = true;
            ListStr("\r\n\r\nError Count =");
            Out10(errcnt);

            ListStr("\r\nSymbol Table size = ");
            for (int i = 1; i < symcount; i++) used += syms[i].Len + 8;
            Out10(used);

            ListStr("Free space =        ");
            {
                int free = CODEMAX - codep;
                Out10(free > 0xFFFF ? 0xFFFF : free);
            }
            CrLf();

            if (hexfp != null)
            {
                if (hexdatacount >= 0) HexCloseRec();
                byte[] tail = Encoding.ASCII.GetBytes(":0000000000\r\n");
                hexfp.Write(tail, 0, tail.Length);
                hexfp.WriteByte(0x1A);
                hexfp.Flush();
                hexfp.Close();
                hexfp = null;
            }

            if (comfp != null)
            {
                int start = (combase >= 0x100) ? 0x100 : (combase >= 0 ? combase : 0x100);
                int len = (comtop >= start) ? (comtop - start + 1) : 0;
                if (len > 0) comfp.Write(combuf, start, len);
                comfp.Flush();
                comfp.Close();
                comfp = null;
            }

            if (OptSymtab)
            {
                int col = 0;
                ListStr("\r\nSymbol Table\r\n\r\n");
                DumpNode(symbase, ref col);
                if (col != 0) CrLf();
            }

            if (lstfp != null)
            {
                lstfp.Flush();
                lstfp.Close();
                lstfp = null;
            }
        }

        /* ------------------------------ 入口 ------------------------------- */
        public static string NameWith(string src, string ext)
        {
            int dot = src.LastIndexOf('.');
            int slash = src.LastIndexOfAny(new char[] { '/', '\\' });
            if (dot > slash) return src.Substring(0, dot) + ext;
            return src + ext;
        }

        static byte[] ReadFile(string name, out int len)
        {
            len = 0;
            if (!File.Exists(name)) return null;
            byte[] raw = File.ReadAllBytes(name);
            MemoryStream ms = new MemoryStream(raw.Length * 2 + 4);
            for (int i = 0; i < raw.Length; i++)
            {
                if (raw[i] == 13)
                {
                    ms.WriteByte(13);
                    if (i + 1 < raw.Length && raw[i + 1] == 10) i++;
                    ms.WriteByte(10);
                }
                else if (raw[i] == 10)
                {
                    ms.WriteByte(13);
                    ms.WriteByte(10);
                }
                else ms.WriteByte(raw[i]);
            }
            byte[] buf = ms.ToArray();
            len = buf.Length;
            return buf;
        }

        public int Run(string srcName, bool genCom, bool genHex, bool genLst)
        {
            InitTables();

            srcdata = ReadFile(srcName, out srclen);
            if (srcdata == null)
            {
                Console.Error.Write("\r\nFile not found\r\n");
                return 1;
            }

            try
            {
                if (genCom)
                    comfp = new FileStream(NameWith(srcName, ".COM"), FileMode.Create, FileAccess.Write);
                if (genHex)
                    hexfp = new FileStream(NameWith(srcName, ".HEX"), FileMode.Create, FileAccess.Write);
                if (genLst)
                {
                    lstfp = new FileStream(NameWith(srcName, ".PRN"), FileMode.Create, FileAccess.Write);
                    lst_on = true;
                }

                srcpos = 0;
                pc = 0; oldpc = 0;
                symbase = 0; symcount = 1;
                ifflg = 0; chklab = 0;
                lstre = 0xFFFF; retnode = 0;
                datsiz = 0; flagch = -1; maxflag = 1;
                bcount = 4; reloc = 0; codep = 1; iy = 0;
                symtok = -1; finished = false;

                Pass1();
                DoEnd();
            }
            catch (AsmException e)
            {
                if (e.Code < 0) return 1;
                throw;
            }
            return 0;
        }


    }
}
