{ @author: Sylvain Maltais (support@gladir.com)
  @created: 2026
  @website(https://www.gladir.com/linux-0)
  @abstract(Target: LPC -3X)
  @description: /bin/grep (egrep, fgrep) : recherche de motifs dans des
      fichiers (BRE, ERE, chaines fixes) : -E -F -G -e -f -i -v -w -x -c -l
      -L -o -q -s -n -b -H -h -r -R -A -B -C -m -a -z --include --exclude.
}

Program GREP;

{ ---- moteur d'expressions regulieres POSIX (BRE et ERE, extensions GNU) ----
  ReCompile(Pat, Ere, Icase) -> programme (ou -1, ReErr) ;
  ReSearch(Prog, Base, Len, From, Longest) : texte lu par Mem[0:Base + i] ;
  resultats ReCap[2k], ReCap[2k+1] (debut, fin du groupe k, -1 si absent) }
Const
  ReMaxProg = 24575;
  ReMaxSet  = 255;
  ReOpChar = 1;  ReOpAny = 2;   ReOpSet = 3;   ReOpBol = 4;
  ReOpEol = 5;   ReOpWb = 6;    ReOpNwb = 7;   ReOpWbeg = 8;
  ReOpWend = 9;  ReOpSave = 10; ReOpSplit = 11; ReOpJmp = 12;
  ReOpBref = 13; ReOpMatch = 14; ReOpStar = 15; ReOpMark = 16;
  ReOpChk = 17;  ReOpNop = 18;

Type
  TReIns = Record
    Op, C : Byte;
    X, Y, Z : LongInt;
  End;

Var
  ReProg : Array[0..ReMaxProg] Of TReIns;
  ReN : LongInt;
  ReSets : Array[0..8191] Of Byte;
  ReSetN : LongInt;
  ReCap : Array[0..19] Of LongInt;
  ReBestCap : Array[0..19] Of LongInt;
  ReMarks : Array[0..63] Of LongInt;
  ReErr : String;
  RePat : String;
  RePos, ReGroups, ReLoops : LongInt;
  ReEre, ReIcase, ReHasAlt, ReBad : Boolean;
  ReBase, ReLen, ReBest : LongInt;
  ReLongest : Boolean;

{ ---------- compilation ---------- }

Function ReIsWord(C : LongInt) : Boolean;
Begin
  ReIsWord := ((C >= 48) And (C <= 57)) Or ((C >= 65) And (C <= 90)) Or
              ((C >= 97) And (C <= 122)) Or (C = 95);
End;

Function ReFold(C : LongInt) : LongInt;
Begin
  If (C >= 65) And (C <= 90) Then ReFold := C + 32 Else ReFold := C;
End;

Procedure ReFail(Const Msg : String);
Begin
  If Not ReBad Then ReErr := Msg;
  ReBad := True;
End;

Function ReEmit(Op, C : LongInt; X, Y, Z : LongInt) : LongInt;
Begin
  If ReN >= ReMaxProg Then
  Begin
    ReFail('regular expression too big');
    ReEmit := 0;
    Exit;
  End;
  ReProg[ReN].Op := Op;
  ReProg[ReN].C := C;
  ReProg[ReN].X := X;
  ReProg[ReN].Y := Y;
  ReProg[ReN].Z := Z;
  ReEmit := ReN;
  Inc(ReN);
End;

{ insere une instruction a la position P (decale le reste vers le haut) }
Procedure ReInsert(P, Op, X, Y : LongInt);
Var K : LongInt;
Begin
  If ReN >= ReMaxProg Then
  Begin
    ReFail('regular expression too big');
    Exit;
  End;
  K := ReN;
  While K > P Do
  Begin
    ReProg[K] := ReProg[K - 1];
    Dec(K);
  End;
  Inc(ReN);
  ReProg[P].Op := Op;
  ReProg[P].C := 0;
  ReProg[P].X := X;
  ReProg[P].Y := Y;
  ReProg[P].Z := 0;
End;

Function ReNewSet : LongInt;
Var K : LongInt;
Begin
  If ReSetN >= ReMaxSet Then
  Begin
    ReFail('too many character classes');
    ReNewSet := 0;
    Exit;
  End;
  For K := 0 To 31 Do ReSets[ReSetN * 32 + K] := 0;
  ReNewSet := ReSetN;
  Inc(ReSetN);
End;

Procedure ReSetBit(S, C : LongInt);
Begin
  ReSets[S * 32 + (C Shr 3)] := ReSets[S * 32 + (C Shr 3)] Or
                                (1 Shl (C And 7));
End;

Function ReGetBit(S, C : LongInt) : Boolean;
Begin
  ReGetBit := (ReSets[S * 32 + (C Shr 3)] And (1 Shl (C And 7))) <> 0;
End;

Procedure ReSetAddC(S, C : LongInt);
Begin
  ReSetBit(S, C);
  If ReIcase Then
  Begin
    If (C >= 65) And (C <= 90) Then ReSetBit(S, C + 32);
    If (C >= 97) And (C <= 122) Then ReSetBit(S, C - 32);
  End;
End;

Function ReInCls(Const Nm : String; C : LongInt) : Boolean;
Begin
  ReInCls := False;
  If Nm = 'alpha' Then ReInCls := ((C >= 65) And (C <= 90)) Or
                                  ((C >= 97) And (C <= 122));
  If Nm = 'digit' Then ReInCls := (C >= 48) And (C <= 57);
  If Nm = 'alnum' Then ReInCls := ((C >= 65) And (C <= 90)) Or
    ((C >= 97) And (C <= 122)) Or ((C >= 48) And (C <= 57));
  If Nm = 'upper' Then ReInCls := ((C >= 65) And (C <= 90)) Or
    (ReIcase And (C >= 97) And (C <= 122));
  If Nm = 'lower' Then ReInCls := ((C >= 97) And (C <= 122)) Or
    (ReIcase And (C >= 65) And (C <= 90));
  If Nm = 'space' Then ReInCls := (C = 32) Or ((C >= 9) And (C <= 13));
  If Nm = 'blank' Then ReInCls := (C = 32) Or (C = 9);
  If Nm = 'punct' Then ReInCls := ((C >= 33) And (C <= 47)) Or
    ((C >= 58) And (C <= 64)) Or ((C >= 91) And (C <= 96)) Or
    ((C >= 123) And (C <= 126));
  If Nm = 'print' Then ReInCls := (C >= 32) And (C <= 126);
  If Nm = 'graph' Then ReInCls := (C >= 33) And (C <= 126);
  If Nm = 'cntrl' Then ReInCls := (C < 32) Or (C = 127);
  If Nm = 'xdigit' Then ReInCls := ((C >= 48) And (C <= 57)) Or
    ((C >= 65) And (C <= 70)) Or ((C >= 97) And (C <= 102));
End;

Procedure ReSetClass(S : LongInt; Const Nm : String);
Var C : LongInt;
Begin
  For C := 0 To 255 Do
    If ReInCls(Nm, C) Then ReSetBit(S, C);
End;

{ [ ... ] : RePos pointe apres le crochet ouvrant }
Procedure ReBracket;
Var S, C, C2, K : LongInt;
    Neg, First : Boolean;
    Nm : String;
Begin
  S := ReNewSet;
  Neg := False;
  If (RePos <= Length(RePat)) And (RePat[RePos] = '^') Then
  Begin
    Neg := True;
    Inc(RePos);
  End;
  First := True;
  While True Do
  Begin
    If RePos > Length(RePat) Then
    Begin
      ReFail('unmatched [');
      Exit;
    End;
    C := Ord(RePat[RePos]);
    If (C = 93) And (Not First) Then
    Begin
      Inc(RePos);
      Break;
    End;
    First := False;
    If (C = 91) And (RePos < Length(RePat)) And
       (RePat[RePos + 1] = ':') Then
    Begin
      K := RePos + 2;
      Nm := '';
      While (K < Length(RePat)) And (RePat[K] <> ':') Do
      Begin
        Nm := Nm + RePat[K];
        Inc(K);
      End;
      If (K < Length(RePat)) And (RePat[K + 1] = ']') Then
      Begin
        ReSetClass(S, Nm);
        RePos := K + 2;
        Continue;
      End;
    End;
    If (C = 91) And (RePos < Length(RePat)) And
       ((RePat[RePos + 1] = '.') Or (RePat[RePos + 1] = '=')) Then
    Begin
      { [.x.] ou [=x=] : le caractere seul }
      If (RePos + 4 <= Length(RePat)) Then
      Begin
        ReSetAddC(S, Ord(RePat[RePos + 2]));
        RePos := RePos + 5;
        Continue;
      End;
    End;
    Inc(RePos);
    If (RePos + 1 <= Length(RePat)) And (RePat[RePos] = '-') And
       (RePat[RePos + 1] <> ']') Then
    Begin
      C2 := Ord(RePat[RePos + 1]);
      RePos := RePos + 2;
      For K := C To C2 Do ReSetAddC(S, K);
    End
    Else ReSetAddC(S, C);
  End;
  If Neg Then
    For K := 0 To 255 Do
      If ReGetBit(S, K) Then ReSets[S * 32 + (K Shr 3)] :=
        ReSets[S * 32 + (K Shr 3)] And (Not (1 Shl (K And 7)))
      Else ReSets[S * 32 + (K Shr 3)] :=
        ReSets[S * 32 + (K Shr 3)] Or (1 Shl (K And 7));
  ReEmit(ReOpSet, 0, S, 0, 0);
End;

Procedure ReAlt; Forward;

Function ReCanBeEmpty(P0, P1 : LongInt) : Boolean;
Var K : LongInt; Cons : Boolean;
Begin
  Cons := False;
  For K := P0 To P1 - 1 Do
    If (ReProg[K].Op = ReOpChar) Or (ReProg[K].Op = ReOpAny) Or
       (ReProg[K].Op = ReOpSet) Then Cons := True;
  ReCanBeEmpty := Not Cons;
End;

{ applique un quantificateur {Mn,Mx} (Mx < 0 : sans limite) au bloc
  [PS, ReN) : l'atome est recopie (adresses relatives) }
Var
  ReTmp : Array[0..1023] Of TReIns;

Procedure ReRepeat(PS, Mn, Mx : LongInt);
Var N, K, J, S0, Cnt : LongInt;
    Op : LongInt;
Begin
  N := ReN - PS;
  Op := ReProg[PS].Op;
  If (N = 1) And ((Op = ReOpChar) Or (Op = ReOpAny) Or (Op = ReOpSet)) Then
  Begin
    { repetition d'un seul caractere : instruction STAR }
    ReProg[PS].Z := Mx;
    ReProg[PS].Y := Mn;
    If Op = ReOpChar Then ReProg[PS].X := -1 - ReProg[PS].C
    Else If Op = ReOpAny Then ReProg[PS].X := -300;
    ReProg[PS].Op := ReOpStar;
    Exit;
  End;
  If (Mn = 1) And (Mx = 1) Then Exit;
  If N > 1023 Then
  Begin
    ReFail('regular expression too big');
    Exit;
  End;
  For J := 0 To N - 1 Do ReTmp[J] := ReProg[PS + J];
  ReN := PS;
  If (Mn = 0) And (Mx = 0) Then Exit;
  If ReN + (Mn + 4) * (N + 2) + 2 * (Mx - Mn + 1) * (N + 2) > ReMaxProg Then
  Begin
    ReFail('regular expression too big');
    Exit;
  End;
  For K := 1 To Mn Do
    For J := 0 To N - 1 Do
      ReEmit(ReTmp[J].Op, ReTmp[J].C, ReTmp[J].X, ReTmp[J].Y, ReTmp[J].Z);
  If Mx < 0 Then
  Begin
    Inc(ReLoops);
    S0 := ReEmit(ReOpSplit, 0, 1, N + 4, 0);
    ReEmit(ReOpMark, 0, ReLoops Mod 64, 0, 0);
    For J := 0 To N - 1 Do
      ReEmit(ReTmp[J].Op, ReTmp[J].C, ReTmp[J].X, ReTmp[J].Y, ReTmp[J].Z);
    ReEmit(ReOpChk, 0, ReLoops Mod 64, 0, 0);
    ReEmit(ReOpJmp, 0, -(N + 3), 0, 0);
    Exit;
  End;
  Cnt := Mx - Mn;
  S0 := ReN;
  For K := 1 To Cnt Do
  Begin
    ReEmit(ReOpSplit, 0, 1, 0, 0);
    For J := 0 To N - 1 Do
      ReEmit(ReTmp[J].Op, ReTmp[J].C, ReTmp[J].X, ReTmp[J].Y, ReTmp[J].Z);
  End;
  For K := 0 To Cnt - 1 Do
    ReProg[S0 + K * (N + 1)].Y := ReN - (S0 + K * (N + 1));
End;

Procedure ReAtomSeq;
Var PS, Mn, Mx, G, K, Dep, C : LongInt;
    Ch : Char;
    Done, AtStart, NextEnd : Boolean;

  Function AtSeqEnd : Boolean;
  Begin
    If RePos > Length(RePat) Then AtSeqEnd := True
    Else If ReEre Then
      AtSeqEnd := (RePat[RePos] = '|') Or (RePat[RePos] = ')')
    Else AtSeqEnd := (RePat[RePos] = '\') And (RePos < Length(RePat)) And
      ((RePat[RePos + 1] = '|') Or (RePat[RePos + 1] = ')'));
  End;

  Function ReadNum(Var N : LongInt) : Boolean;
  Begin
    ReadNum := False;
    N := 0;
    While (RePos <= Length(RePat)) And (RePat[RePos] >= '0') And
          (RePat[RePos] <= '9') Do
    Begin
      N := N * 10 + Ord(RePat[RePos]) - 48;
      Inc(RePos);
      ReadNum := True;
    End;
  End;

  { intervalle apres '{' ou '\{' : renvoie False si ce n'est pas un
    intervalle valide (ERE : '{' litteral) }
  Function Interval(Var A, B : LongInt) : Boolean;
  Var Sv : LongInt; Okn : Boolean;
  Begin
    Interval := False;
    Sv := RePos;
    Okn := ReadNum(A);
    B := A;
    If (RePos <= Length(RePat)) And (RePat[RePos] = ',') Then
    Begin
      Inc(RePos);
      If Not ReadNum(B) Then B := -1;
      If Not Okn Then A := 0;
    End
    Else If Not Okn Then
    Begin
      RePos := Sv;
      Exit;
    End;
    If ReEre Then
    Begin
      If (RePos <= Length(RePat)) And (RePat[RePos] = '}') Then
      Begin
        Inc(RePos);
        Interval := True;
      End
      Else RePos := Sv;
    End
    Else If (RePos + 1 <= Length(RePat)) And (RePat[RePos] = '\') And
            (RePat[RePos + 1] = '}') Then
    Begin
      RePos := RePos + 2;
      Interval := True;
    End
    Else RePos := Sv;
  End;

  Procedure Quant;
  Var Q : Boolean;
  Begin
    While (RePos <= Length(RePat)) And (Not ReBad) Do
    Begin
      Ch := RePat[RePos];
      Q := False;
      If Ch = '*' Then
      Begin
        Inc(RePos); Mn := 0; Mx := -1; Q := True;
      End
      Else If ReEre And (Ch = '+') Then
      Begin
        Inc(RePos); Mn := 1; Mx := -1; Q := True;
      End
      Else If ReEre And (Ch = '?') Then
      Begin
        Inc(RePos); Mn := 0; Mx := 1; Q := True;
      End
      Else If ReEre And (Ch = '{') Then
      Begin
        Inc(RePos);
        If Interval(Mn, Mx) Then Q := True Else Dec(RePos);
      End
      Else If (Not ReEre) And (Ch = '\') And (RePos < Length(RePat)) Then
      Begin
        If RePat[RePos + 1] = '+' Then
        Begin
          RePos := RePos + 2; Mn := 1; Mx := -1; Q := True;
        End
        Else If RePat[RePos + 1] = '?' Then
        Begin
          RePos := RePos + 2; Mn := 0; Mx := 1; Q := True;
        End
        Else If RePat[RePos + 1] = '{' Then
        Begin
          RePos := RePos + 2;
          If Interval(Mn, Mx) Then Q := True
          Else ReFail('invalid content of \{\}');
        End;
      End;
      If Not Q Then Break;
      ReRepeat(PS, Mn, Mx);
    End;
  End;

Begin
  AtStart := True;
  While (Not AtSeqEnd) And (Not ReBad) Do
  Begin
    PS := ReN;
    C := Ord(RePat[RePos]);
    Ch := RePat[RePos];
    Inc(RePos);
    Done := False;
    If Ch = '\' Then
    Begin
      If RePos > Length(RePat) Then
      Begin
        ReFail('trailing backslash');
        Exit;
      End;
      Ch := RePat[RePos];
      Inc(RePos);
      If (Not ReEre) And (Ch = '(') Then
      Begin
        Inc(ReGroups);
        G := ReGroups;
        If G > 9 Then ReFail('too many groups');
        ReEmit(ReOpSave, 0, 2 * G, 0, 0);
        ReAlt;
        If (RePos + 1 <= Length(RePat)) And (RePat[RePos] = '\') And
           (RePat[RePos + 1] = ')') Then RePos := RePos + 2
        Else ReFail('unmatched ( or \(');
        ReEmit(ReOpSave, 0, 2 * G + 1, 0, 0);
        Done := True;
      End
      Else If (Ch >= '1') And (Ch <= '9') Then
      Begin
        ReEmit(ReOpBref, 0, Ord(Ch) - 48, 0, 0);
        Done := True;
      End
      Else If Ch = 'w' Then
      Begin
        K := ReNewSet;
        For C := 0 To 255 Do If ReIsWord(C) Then ReSetBit(K, C);
        ReEmit(ReOpSet, 0, K, 0, 0); Done := True;
      End
      Else If Ch = 'W' Then
      Begin
        K := ReNewSet;
        For C := 0 To 255 Do If Not ReIsWord(C) Then ReSetBit(K, C);
        ReEmit(ReOpSet, 0, K, 0, 0); Done := True;
      End
      Else If Ch = 's' Then
      Begin
        K := ReNewSet;
        ReSetClass(K, 'space');
        ReEmit(ReOpSet, 0, K, 0, 0); Done := True;
      End
      Else If Ch = 'S' Then
      Begin
        K := ReNewSet;
        For C := 0 To 255 Do
          If Not ((C = 32) Or ((C >= 9) And (C <= 13))) Then ReSetBit(K, C);
        ReEmit(ReOpSet, 0, K, 0, 0); Done := True;
      End
      Else If Ch = 'b' Then
      Begin ReEmit(ReOpWb, 0, 0, 0, 0); Done := True; End
      Else If Ch = 'B' Then
      Begin ReEmit(ReOpNwb, 0, 0, 0, 0); Done := True; End
      Else If Ch = '<' Then
      Begin ReEmit(ReOpWbeg, 0, 0, 0, 0); Done := True; End
      Else If Ch = '>' Then
      Begin ReEmit(ReOpWend, 0, 0, 0, 0); Done := True; End
      Else If Ch = '`' Then
      Begin ReEmit(ReOpBol, 0, 0, 0, 0); Done := True; End
      Else If Ch = '''' Then
      Begin ReEmit(ReOpEol, 0, 0, 0, 0); Done := True; End
      Else If Ch = 'n' Then C := 10
      Else If Ch = 't' Then C := 9
      Else C := Ord(Ch);
      If Not Done Then
      Begin
        If ReIcase And (ReFold(C) <> C) Or
           (ReIcase And (C >= 97) And (C <= 122)) Then
        Begin
          K := ReNewSet;
          ReSetAddC(K, C);
          ReEmit(ReOpSet, 0, K, 0, 0);
        End
        Else ReEmit(ReOpChar, C, 0, 0, 0);
      End;
    End
    Else If ReEre And (Ch = '(') Then
    Begin
      Inc(ReGroups);
      G := ReGroups;
      If G > 9 Then ReFail('too many groups');
      ReEmit(ReOpSave, 0, 2 * G, 0, 0);
      ReAlt;
      If (RePos <= Length(RePat)) And (RePat[RePos] = ')') Then Inc(RePos)
      Else ReFail('unmatched (');
      ReEmit(ReOpSave, 0, 2 * G + 1, 0, 0);
    End
    Else If Ch = '[' Then ReBracket
    Else If Ch = '.' Then ReEmit(ReOpAny, 0, 0, 0, 0)
    Else If (Ch = '^') And (ReEre Or AtStart) Then
      ReEmit(ReOpBol, 0, 0, 0, 0)
    Else If (Ch = '$') And (ReEre Or AtSeqEnd) Then
      ReEmit(ReOpEol, 0, 0, 0, 0)
    Else If (Ch = '*') And AtStart And (Not ReEre) Then
      ReEmit(ReOpChar, 42, 0, 0, 0)
    Else If ReEre And ((Ch = '*') Or (Ch = '+') Or (Ch = '?')) And
            AtStart Then
      ReEmit(ReOpChar, C, 0, 0, 0)
    Else
    Begin
      If ReIcase And (((C >= 65) And (C <= 90)) Or
                      ((C >= 97) And (C <= 122))) Then
      Begin
        K := ReNewSet;
        ReSetAddC(K, C);
        ReEmit(ReOpSet, 0, K, 0, 0);
      End
      Else ReEmit(ReOpChar, C, 0, 0, 0);
    End;
    AtStart := False;
    { quantificateurs }
    If ReProg[PS].Op <> ReOpBol Then Quant
    Else If ReEre Then Quant;
    { un groupe ou un atome quantifie : le bloc [PS, ReN) }
    If ReBad Then Exit;
  End;
End;

Procedure ReAlt;
Var S, J : LongInt; HaveAlt : Boolean;
Begin
  S := ReN;
  ReAtomSeq;
  If ReBad Then Exit;
  HaveAlt := False;
  If ReEre Then HaveAlt := (RePos <= Length(RePat)) And (RePat[RePos] = '|')
  Else HaveAlt := (RePos < Length(RePat)) And (RePat[RePos] = '\') And
                  (RePat[RePos + 1] = '|');
  If HaveAlt Then
  Begin
    ReHasAlt := True;
    If ReEre Then Inc(RePos) Else RePos := RePos + 2;
    ReInsert(S, ReOpSplit, 1, 0);
    J := ReEmit(ReOpJmp, 0, 0, 0, 0);
    ReProg[S].Y := J - S + 1;
    ReAlt;
    ReProg[J].X := ReN - J;
  End;
End;

{ compile Pat ; renvoie l'adresse du programme ou -1 }
Function ReCompile(Const Pat : String; Ere, Icase : Boolean) : LongInt;
Var Start : LongInt;
Begin
  RePat := Pat;
  RePos := 1;
  ReEre := Ere;
  ReIcase := Icase;
  ReBad := False;
  ReErr := '';
  ReGroups := 0;
  ReLoops := 0;
  ReHasAlt := False;
  Start := ReN;
  ReEmit(ReOpSave, 0, 0, 0, 0);
  ReAlt;
  If (Not ReBad) And (RePos <= Length(RePat)) Then
  Begin
    If ReEre Then ReFail('unmatched )')
    Else ReFail('unmatched \)');
  End;
  ReEmit(ReOpSave, 0, 1, 0, 0);
  ReEmit(ReOpMatch, 0, 0, 0, 0);
  If ReBad Then
  Begin
    ReN := Start;
    ReCompile := -1;
    Exit;
  End;
  { le drapeau "alternative" est range dans le Z de l'instruction de tete }
  If ReHasAlt Then ReProg[Start].Z := 1 Else ReProg[Start].Z := 0;
  ReProg[Start].Y := ReGroups;
  ReCompile := Start;
End;

{ ---------- execution ---------- }

Function ReWordAt(P : LongInt) : Boolean;
Begin
  If (P < 0) Or (P >= ReLen) Then ReWordAt := False
  Else ReWordAt := ReIsWord(Mem[0:ReBase + P]);
End;

Function ReRun(Pc0, Sp0 : LongInt) : Boolean;
Var Pc, Sp, K, N, Mx, I, C, Old, G0, G1 : LongInt;
    Op : LongInt;
Begin
  Pc := Pc0;
  Sp := Sp0;
  ReRun := False;
  While True Do
  Begin
    Op := ReProg[Pc].Op;
    Case Op Of
      ReOpChar :
        If (Sp < ReLen) And (Mem[0:ReBase + Sp] = ReProg[Pc].C) Then
        Begin
          Inc(Pc);
          Inc(Sp);
        End
        Else Exit;
      ReOpAny :
        If Sp < ReLen Then
        Begin
          Inc(Pc);
          Inc(Sp);
        End
        Else Exit;
      ReOpSet :
        If (Sp < ReLen) And ReGetBit(ReProg[Pc].X, Mem[0:ReBase + Sp]) Then
        Begin
          Inc(Pc);
          Inc(Sp);
        End
        Else Exit;
      ReOpBol :
        If Sp = 0 Then Inc(Pc) Else Exit;
      ReOpEol :
        If Sp = ReLen Then Inc(Pc) Else Exit;
      ReOpWb :
        If ReWordAt(Sp - 1) <> ReWordAt(Sp) Then Inc(Pc) Else Exit;
      ReOpNwb :
        If ReWordAt(Sp - 1) = ReWordAt(Sp) Then Inc(Pc) Else Exit;
      ReOpWbeg :
        If (Not ReWordAt(Sp - 1)) And ReWordAt(Sp) Then Inc(Pc) Else Exit;
      ReOpWend :
        If ReWordAt(Sp - 1) And (Not ReWordAt(Sp)) Then Inc(Pc) Else Exit;
      ReOpSave :
        Begin
          K := ReProg[Pc].X;
          Old := ReCap[K];
          ReCap[K] := Sp;
          If ReRun(Pc + 1, Sp) Then
          Begin
            ReRun := True;
            Exit;
          End;
          ReCap[K] := Old;
          Exit;
        End;
      ReOpSplit :
        Begin
          If ReRun(Pc + ReProg[Pc].X, Sp) Then
          Begin
            ReRun := True;
            Exit;
          End;
          Pc := Pc + ReProg[Pc].Y;
        End;
      ReOpJmp :
        Pc := Pc + ReProg[Pc].X;
      ReOpNop :
        Inc(Pc);
      ReOpMark :
        Begin
          K := ReProg[Pc].X;
          Old := ReMarks[K];
          ReMarks[K] := Sp;
          If ReRun(Pc + 1, Sp) Then
          Begin
            ReRun := True;
            Exit;
          End;
          ReMarks[K] := Old;
          Exit;
        End;
      ReOpChk :
        If ReMarks[ReProg[Pc].X] <> Sp Then Inc(Pc) Else Exit;
      ReOpBref :
        Begin
          K := ReProg[Pc].X;
          G0 := ReCap[2 * K];
          G1 := ReCap[2 * K + 1];
          If (G0 < 0) Or (G1 < G0) Then Exit;
          N := G1 - G0;
          If Sp + N > ReLen Then Exit;
          For I := 0 To N - 1 Do
            If Mem[0:ReBase + G0 + I] <> Mem[0:ReBase + Sp + I] Then Exit;
          Sp := Sp + N;
          Inc(Pc);
        End;
      ReOpStar :
        Begin
          Mx := ReProg[Pc].Z;
          If (Mx < 0) Or (Mx > ReLen - Sp) Then Mx := ReLen - Sp;
          N := 0;
          K := ReProg[Pc].X;
          If K <= -300 Then N := Mx
          Else If K < 0 Then
          Begin
            C := -1 - K;
            While (N < Mx) And (Mem[0:ReBase + Sp + N] = C) Do Inc(N);
          End
          Else
            While (N < Mx) And ReGetBit(K, Mem[0:ReBase + Sp + N]) Do
              Inc(N);
          If N < ReProg[Pc].Y Then Exit;
          I := N;
          While I >= ReProg[Pc].Y Do
          Begin
            If ReRun(Pc + 1, Sp + I) Then
            Begin
              ReRun := True;
              Exit;
            End;
            Dec(I);
          End;
          Exit;
        End;
      ReOpMatch :
        Begin
          If ReLongest Then
          Begin
            If Sp > ReBest Then
            Begin
              ReBest := Sp;
              For K := 0 To 19 Do ReBestCap[K] := ReCap[K];
              ReBestCap[1] := Sp;
            End;
            Exit;
          End;
          ReCap[1] := Sp;
          ReRun := True;
          Exit;
        End;
    Else
      Exit;
    End;
  End;
End;

{ cherche le programme Prog dans Mem[0:Base .. Base+Len-1] a partir de From ;
  Vrai si trouve ; ReCap[0..1] = debut/fin }
Function ReSearch(Prog, Base, Len, From : LongInt; Longest : Boolean)
         : Boolean;
Var S, K, FirstC : LongInt;
Begin
  ReBase := Base;
  ReLen := Len;
  ReSearch := False;
  ReLongest := Longest And (ReProg[Prog].Z = 1);
  FirstC := -1;
  If (ReProg[Prog + 1].Op = ReOpChar) Then FirstC := ReProg[Prog + 1].C;
  S := From;
  While S <= Len Do
  Begin
    If (FirstC >= 0) And (S < Len) And (Mem[0:Base + S] <> FirstC) Then
    Begin
      Inc(S);
      Continue;
    End;
    If (FirstC >= 0) And (S >= Len) Then Break;
    For K := 0 To 19 Do ReCap[K] := -1;
    ReBest := -1;
    If ReLongest Then
    Begin
      ReRun(Prog, S);
      If ReBest >= 0 Then
      Begin
        For K := 0 To 19 Do ReCap[K] := ReBestCap[K];
        ReSearch := True;
        Exit;
      End;
    End
    Else If ReRun(Prog, S) Then
    Begin
      ReSearch := True;
      Exit;
    End;
    Inc(S);
  End;
End;

Const
  UsageW : Array[1..5] Of PChar =
    ('Usage : ', 'Usage: ', 'Aufruf: ', 'Uso: ', 'Uso: ');
  MaxPat = 64;
  LMax = 262143;
  CtxMax = 32;
  CtxLen = 2048;

Var
  Pats : Array[1..MaxPat] Of LongInt;
  NPat : LongInt;
  PatText : Array[1..MaxPat] Of String;
  Ere, Fixed, Icase, Invert, WordM, LineM, CountM, ListM, ListN, OnlyM,
  Quiet, NoMsg, NumM, ByteM, WithName, NoName, Recurse, TextM, ZeroM,
  Deref : Boolean;
  MaxCount, After, Before : LongInt;
  Incl, Excl, ExclDir : Array[1..8] Of String;
  NIncl, NExcl, NExclDir : LongInt;
  Status : LongInt;
  OutBuf : Array[0..32767] Of Char;
  OutN : LongInt;
  InBuf : Array[0..65535] Of Byte;
  InPos, InLen, InFd : LongInt;
  LBuf : Array[0..LMax] Of Char;
  LLen : LongInt;
  LOff, NextOff : LongInt;
  Ctx : Array[0..CtxMax * CtxLen - 1] Of Char;
  CtxN : Array[0..CtxMax - 1] Of LongInt;
  CtxNo : Array[0..CtxMax - 1] Of LongInt;
  CtxOff : Array[0..CtxMax - 1] Of LongInt;
  CtxCnt, CtxHead : LongInt;
  FileName : String;
  Sep : Char;
  Printed : Boolean;

Function PS(P : PChar) : String;
Var X : String;
Begin
  X := '';
  While P^ <> #0 Do
  Begin
    X := X + P^;
    Inc(P);
  End;
  PS := X;
End;

Function NumS(V : LongInt) : String;
Var S : String;
Begin
  Str(V, S);
  NumS := S;
End;

Procedure Flush;
Begin
  If OutN > 0 Then SysWrite(1, OutBuf[0], OutN);
  OutN := 0;
End;

Procedure OutC(C : Char);
Begin
  If OutN >= 32768 Then Flush;
  OutBuf[OutN] := C;
  Inc(OutN);
End;

Procedure OutS(Const S : String);
Var K : LongInt;
Begin
  For K := 1 To Length(S) Do OutC(S[K]);
End;

Procedure OutMem(Base, N : LongInt);
Var K : LongInt;
Begin
  For K := 0 To N - 1 Do OutC(Chr(Mem[0:Base + K]));
End;

Procedure Die(Const Msg : String; Code : LongInt);
Begin
  Flush;
  SysPut(2, 'grep: ' + Msg + #10);
  SysExit(Code);
End;

Procedure Usage;
Begin
  Flush;
  SysPut(2, PS(UsageW[SysLang]) +
    'grep [-EFGivwxclLoqsnbHhrRaz] [-e motif] [-f fichier] [-A N] [-B N] ' +
    '[-C N] [-m N] [motif] [fichier...]' + #10);
  SysExit(2);
End;

{ ---------- motifs ---------- }

Function EscapeFixed(Const S : String) : String;
Var K : LongInt; R : String;
Begin
  R := '';
  For K := 1 To Length(S) Do
  Begin
    If Pos(S[K], '\.[]*^$') > 0 Then R := R + '\';
    R := R + S[K];
  End;
  EscapeFixed := R;
End;

Procedure AddPat(Const P : String);
Var Pr : LongInt; Q : String;
Begin
  If NPat >= MaxPat Then Die('trop de motifs', 2);
  If Fixed Then Q := EscapeFixed(P) Else Q := P;
  If Fixed Then Pr := ReCompile(Q, False, Icase)
  Else Pr := ReCompile(Q, Ere, Icase);
  If Pr < 0 Then Die(ReErr, 2);
  Inc(NPat);
  Pats[NPat] := Pr;
  PatText[NPat] := P;
End;

Procedure AddPatLines(Const S : String);
Var K : LongInt; Cur : String;
Begin
  Cur := '';
  For K := 1 To Length(S) Do
    If S[K] = #10 Then
    Begin
      AddPat(Cur);
      Cur := '';
    End
    Else Cur := Cur + S[K];
  AddPat(Cur);
End;

Procedure ReadPatFile(Const Fn : String);
Var Fd : LongInt; L : String;
Begin
  If Fn = '-' Then Fd := 0 Else Fd := SysOpen(Fn, 0, 0);
  If Fd < 0 Then Die(Fn + ': ' + SysErrorText(SysErrno), 2);
  While SysReadLine(Fd, L) Do AddPat(L);
  If Fd > 0 Then SysClose(Fd);
End;

{ ---------- lecture ---------- }

Function NextLine : Boolean;
Var C, N : LongInt;
Begin
  NextLine := False;
  LLen := 0;
  LOff := NextOff;
  While True Do
  Begin
    If InPos >= InLen Then
    Begin
      InLen := SysRead(InFd, InBuf[0], 65536);
      InPos := 0;
      If InLen <= 0 Then
      Begin
        InLen := 0;
        If LLen > 0 Then NextLine := True;
        Exit;
      End;
    End;
    C := InBuf[InPos];
    Inc(InPos);
    Inc(NextOff);
    If C = Ord(Sep) Then
    Begin
      NextLine := True;
      Exit;
    End;
    If LLen < LMax Then
    Begin
      LBuf[LLen] := Chr(C);
      Inc(LLen);
    End;
  End;
End;

{ ---------- recherche dans la ligne ---------- }

Function IsW(P : LongInt) : Boolean;
Begin
  If (P < 0) Or (P >= LLen) Then IsW := False
  Else IsW := ReIsWord(Ord(LBuf[P]));
End;

{ cherche la premiere correspondance a partir de From : MS, ME }
Function FindMatch(From : LongInt; Var MS, ME : LongInt) : Boolean;
Var K, Pos0 : LongInt; Found : Boolean; Base : LongInt;
Begin
  FindMatch := False;
  Base := LongInt(@LBuf[0]);
  MS := -1;
  ME := -1;
  For K := 1 To NPat Do
  Begin
    Pos0 := From;
    While Pos0 <= LLen Do
    Begin
      If Not ReSearch(Pats[K], Base, LLen, Pos0, True) Then Break;
      Found := True;
      If LineM Then
        Found := (ReCap[0] = 0) And (ReCap[1] = LLen)
      Else If WordM Then
        Found := (Not IsW(ReCap[0] - 1)) And (Not IsW(ReCap[1])) And
                 (Not ((ReCap[0] > 0) And ReIsWord(Ord(LBuf[ReCap[0]])) And
                       IsW(ReCap[0] - 1)));
      If Found And (ReCap[1] = ReCap[0]) And (From > 0) And
         (ReCap[0] = From) And OnlyM Then Found := False;
      If Found Then
      Begin
        If (MS < 0) Or (ReCap[0] < MS) Or
           ((ReCap[0] = MS) And (ReCap[1] > ME)) Then
        Begin
          MS := ReCap[0];
          ME := ReCap[1];
        End;
        Break;
      End;
      If LineM Then Break;
      Pos0 := ReCap[0] + 1;
    End;
  End;
  FindMatch := MS >= 0;
End;

{ ---------- sortie ---------- }

Procedure Prefix(Const Nm : String; No, Off : LongInt; Sepc : Char);
Begin
  If WithName Then
  Begin
    OutS(Nm);
    OutC(Sepc);
  End;
  If NumM Then
  Begin
    OutS(NumS(No));
    OutC(Sepc);
  End;
  If ByteM Then
  Begin
    OutS(NumS(Off));
    OutC(Sepc);
  End;
End;

Procedure PutCtx(Slot : LongInt; Const Nm : String);
Begin
  Prefix(Nm, CtxNo[Slot], CtxOff[Slot], '-');
  OutMem(LongInt(@Ctx[Slot * CtxLen]), CtxN[Slot]);
  OutC(Sep);
End;

Procedure SaveCtx(No : LongInt);
Var Slot, N : LongInt;
Begin
  If Before <= 0 Then Exit;
  Slot := (CtxHead + CtxCnt) Mod CtxMax;
  If CtxCnt >= Before Then
  Begin
    CtxHead := (CtxHead + 1) Mod CtxMax;
    Dec(CtxCnt);
    Slot := (CtxHead + CtxCnt) Mod CtxMax;
  End;
  N := LLen;
  If N > CtxLen Then N := CtxLen;
  Move(LBuf[0], Ctx[Slot * CtxLen], N);
  CtxN[Slot] := N;
  CtxNo[Slot] := No;
  CtxOff[Slot] := LOff;
  Inc(CtxCnt);
End;

{ ---------- un fichier ---------- }

Procedure DoFd(Fd : LongInt; Const Nm : String);
Var
  No, Hits, MS, ME, From, Pend, LastPrinted, K, Slot : LongInt;
  Sel, Binary, Stop, Any : Boolean;
  Head : Array[0..511] Of Byte;
Begin
  InFd := Fd;
  InPos := 0;
  InLen := 0;
  NextOff := 0;
  No := 0;
  Hits := 0;
  Pend := 0;
  LastPrinted := 0;
  CtxCnt := 0;
  CtxHead := 0;
  Stop := False;
  Binary := False;
  Any := False;
  If Not TextM Then
  Begin
    InLen := SysRead(Fd, InBuf[0], 65536);
    If InLen < 0 Then InLen := 0;
    InPos := 0;
    For K := 0 To InLen - 1 Do
      If (K < 512) And (InBuf[K] = 0) And (Sep <> #0) Then Binary := True;
  End;
  While (Not Stop) And NextLine Do
  Begin
    Inc(No);
    Sel := FindMatch(0, MS, ME);
    If Invert Then Sel := Not Sel;
    If Sel Then
    Begin
      Inc(Hits);
      Any := True;
      If Quiet Then
      Begin
        Status := 0;
        Flush;
        SysExit(0);
      End;
      If ListM Or ListN Then Stop := True
      Else If CountM Then
      Begin
      End
      Else If Binary Then
      Begin
        Stop := True;
      End
      Else
      Begin
        { contexte avant }
        If (After > 0) Or (Before > 0) Then
        Begin
          If LastPrinted = 0 Then
          Begin
            If Printed Then OutS('--' + #10);
          End
          Else If No - CtxCnt > LastPrinted + 1 Then OutS('--' + #10);
          For K := 0 To CtxCnt - 1 Do
            PutCtx((CtxHead + K) Mod CtxMax, Nm);
          CtxCnt := 0;
          CtxHead := 0;
        End;
        If OnlyM And (Not Invert) Then
        Begin
          From := 0;
          While (From <= LLen) And FindMatch(From, MS, ME) Do
          Begin
            If ME > MS Then
            Begin
              Prefix(Nm, No, LOff + MS, ':');
              OutMem(LongInt(@LBuf[0]) + MS, ME - MS);
              OutC(Sep);
            End;
            If ME > MS Then From := ME Else From := ME + 1;
          End;
        End
        Else If Not OnlyM Then
        Begin
          Prefix(Nm, No, LOff, ':');
          OutMem(LongInt(@LBuf[0]), LLen);
          OutC(Sep);
        End;
        LastPrinted := No;
        Printed := True;
        Pend := After;
      End;
      If (MaxCount >= 0) And (Hits >= MaxCount) Then Stop := True;
    End
    Else
    Begin
      If (Pend > 0) And (Not CountM) And (Not ListM) And (Not ListN) And
         (Not Quiet) And (Not Binary) Then
      Begin
        Prefix(Nm, No, LOff, '-');
        OutMem(LongInt(@LBuf[0]), LLen);
        OutC(Sep);
        LastPrinted := No;
        Dec(Pend);
      End
      Else SaveCtx(No);
    End;
    { apres le dernier succes : continuer le contexte apres }
    If Stop And (Pend > 0) And (Not CountM) And (Not ListM) And
       (Not ListN) And (Not Binary) And (MaxCount >= 0) Then
      While (Pend > 0) And NextLine Do
      Begin
        Inc(No);
        Prefix(Nm, No, LOff, '-');
        OutMem(LongInt(@LBuf[0]), LLen);
        OutC(Sep);
        Dec(Pend);
      End;
  End;
  If Any Then Status := 0;
  If CountM And (Not ListM) And (Not ListN) Then
  Begin
    If WithName Then
    Begin
      OutS(Nm);
      OutC(':');
    End;
    OutS(NumS(Hits) + #10);
  End;
  If ListM And Any Then OutS(Nm + #10);
  If ListN And (Not Any) Then
  Begin
    OutS(Nm + #10);
  End;
  If Binary And Any And (Not CountM) And (Not ListM) And (Not ListN) Then
    OutS('Binary file ' + Nm + ' matches' + #10);
End;

Function GlobMatch(Const G, S : String; Gi, Si : LongInt) : Boolean;
Begin
  While Gi <= Length(G) Do
  Begin
    If G[Gi] = '*' Then
    Begin
      While Si <= Length(S) + 1 Do
      Begin
        If GlobMatch(G, S, Gi + 1, Si) Then
        Begin
          GlobMatch := True;
          Exit;
        End;
        Inc(Si);
      End;
      GlobMatch := False;
      Exit;
    End;
    If Si > Length(S) Then
    Begin
      GlobMatch := False;
      Exit;
    End;
    If (G[Gi] <> '?') And (G[Gi] <> S[Si]) Then
    Begin
      GlobMatch := False;
      Exit;
    End;
    Inc(Gi);
    Inc(Si);
  End;
  GlobMatch := Si > Length(S);
End;

Function BaseOf(Const P : String) : String;
Var K : LongInt;
Begin
  K := Length(P);
  While (K > 0) And (P[K] <> '/') Do Dec(K);
  BaseOf := Copy(P, K + 1, 255);
End;

Function Wanted(Const P : String; IsCmdLine : Boolean) : Boolean;
Var K : LongInt; B : String;
Begin
  Wanted := True;
  B := BaseOf(P);
  For K := 1 To NExcl Do
    If GlobMatch(Excl[K], B, 1, 1) Then Wanted := False;
  If NIncl > 0 Then
  Begin
    Wanted := False;
    For K := 1 To NIncl Do
      If GlobMatch(Incl[K], B, 1, 1) Then Wanted := True;
  End;
End;

Procedure DoPath(Const P : String; Top : Boolean);
Var St : TSysStat; Fd, D, Ino, K : LongInt; Nm, Full : String;
    Names : Array[1..256] Of String;
    N : LongInt;
Begin
  If P = '-' Then
  Begin
    If WithName Then DoFd(0, '(standard input)')
    Else DoFd(0, '(standard input)');
    Exit;
  End;
  If SysStat(P, St) <> 0 Then
  Begin
    If Not NoMsg Then
    Begin
      Flush;
      SysPut(2, 'grep: ' + P + ': ' + SysErrorText(SysErrno) + #10);
    End;
    Status := 2;
    Exit;
  End;
  If (St.Mode And $F000) = $4000 Then
  Begin
    If Not Recurse Then
    Begin
      If Not NoMsg Then
      Begin
        Flush;
        SysPut(2, 'grep: ' + P + ': Is a directory' + #10);
      End;
      Exit;
    End;
    For K := 1 To NExclDir Do
      If (Not Top) And GlobMatch(ExclDir[K], BaseOf(P), 1, 1) Then Exit;
    D := SysOpenDir(P);
    If D < 0 Then
    Begin
      Status := 2;
      Exit;
    End;
    N := 0;
    While SysReadDir(D, Nm, Ino) Do
      If (Nm <> '.') And (Nm <> '..') And (N < 256) Then
      Begin
        Inc(N);
        Names[N] := Nm;
      End;
    SysCloseDir(D);
    { tri simple (insertion) }
    For K := 2 To N Do
    Begin
      Nm := Names[K];
      D := K - 1;
      While (D >= 1) And (Names[D] > Nm) Do
      Begin
        Names[D + 1] := Names[D];
        Dec(D);
      End;
      Names[D + 1] := Nm;
    End;
    For K := 1 To N Do
    Begin
      If P[Length(P)] = '/' Then Full := P + Names[K]
      Else Full := P + '/' + Names[K];
      DoPath(Full, False);
    End;
    Exit;
  End;
  If (Not Top) Or (NIncl > 0) Or (NExcl > 0) Then
    If Not Wanted(P, Top) Then Exit;
  Fd := SysOpen(P, 0, 0);
  If Fd < 0 Then
  Begin
    If Not NoMsg Then
    Begin
      Flush;
      SysPut(2, 'grep: ' + P + ': ' + SysErrorText(SysErrno) + #10);
    End;
    Status := 2;
    Exit;
  End;
  DoFd(Fd, P);
  SysClose(Fd);
End;

{ ---------- ligne de commande ---------- }

Var
  I, NArg, J, V : LongInt;
  A, Val1, Prog : String;
  Files : Array[1..64] Of String;
  NFiles : LongInt;
  HavePat, EndOpt : Boolean;

Function NumArg(Const S : String) : LongInt;
Var N, K : LongInt;
Begin
  N := 0;
  For K := 1 To Length(S) Do
    If (S[K] >= '0') And (S[K] <= '9') Then N := N * 10 + Ord(S[K]) - 48
    Else Usage;
  NumArg := N;
End;

Function BaseName(Const P : String) : String;
Begin
  BaseName := BaseOf(P);
End;

Begin
  Sep := #10;
  MaxCount := -1;
  Status := 1;
  NPat := 0;
  NFiles := 0;
  HavePat := False;
  EndOpt := False;
  ReN := 0;
  ReSetN := 0;
  Prog := BaseName(SysArgStr(0));
  Ere := Prog = 'egrep';
  Fixed := Prog = 'fgrep';
  NArg := SysArgCount;
  I := 1;
  { options : on les lit toutes d'abord (i, E, F influencent la compilation) }
  Val1 := '';
  While I < NArg Do
  Begin
    A := SysArgStr(I);
    { options a la DOS (/I /V /N /C /L /W /X /H), compatibles avec l'ancien
      grep du depot }
    If (Not EndOpt) And (Length(A) = 2) And (A[1] = '/') And
       (Pos(A[2], 'IiVvNnCcLlWwXx') > 0) Then
      A := '-' + Chr(Ord(A[2]) Or 32);
    If (Not EndOpt) And (Length(A) = 2) And (A = '/?') Then Usage;
    If (Not EndOpt) And (Length(A) > 1) And (A[1] = '-') Then
    Begin
      If A = '--' Then EndOpt := True
      Else If A = '--ignore-case' Then Icase := True
      Else If A = '--invert-match' Then Invert := True
      Else If A = '--word-regexp' Then WordM := True
      Else If A = '--line-regexp' Then LineM := True
      Else If A = '--count' Then CountM := True
      Else If A = '--files-with-matches' Then ListM := True
      Else If A = '--files-without-match' Then ListN := True
      Else If A = '--only-matching' Then OnlyM := True
      Else If (A = '--quiet') Or (A = '--silent') Then Quiet := True
      Else If A = '--no-messages' Then NoMsg := True
      Else If A = '--line-number' Then NumM := True
      Else If A = '--byte-offset' Then ByteM := True
      Else If A = '--with-filename' Then WithName := True
      Else If A = '--no-filename' Then NoName := True
      Else If (A = '--recursive') Or (A = '--dereference-recursive') Then
        Recurse := True
      Else If A = '--text' Then TextM := True
      Else If A = '--null-data' Then Sep := #0
      Else If A = '--extended-regexp' Then Ere := True
      Else If A = '--fixed-strings' Then Fixed := True
      Else If A = '--basic-regexp' Then Ere := False
      Else If (Copy(A, 1, 7) = '--color') Or (A = '--line-buffered') Or
              (A = '--binary') Or (A = '--no-ignore-case') Then
      Else If Copy(A, 1, 9) = '--regexp=' Then
      Begin
        PatText[1] := Copy(A, 10, 255);
        Files[1] := '';
        { motif differe : compile apres lecture des options }
        Inc(NFiles);
        Files[NFiles] := 'e' + Copy(A, 10, 255);
      End
      Else If Copy(A, 1, 7) = '--file=' Then
      Begin
        Inc(NFiles);
        Files[NFiles] := 'f' + Copy(A, 8, 255);
      End
      Else If Copy(A, 1, 12) = '--max-count=' Then
        MaxCount := NumArg(Copy(A, 13, 20))
      Else If Copy(A, 1, 16) = '--after-context=' Then
        After := NumArg(Copy(A, 17, 20))
      Else If Copy(A, 1, 17) = '--before-context=' Then
        Before := NumArg(Copy(A, 18, 20))
      Else If Copy(A, 1, 10) = '--context=' Then
      Begin
        After := NumArg(Copy(A, 11, 20));
        Before := After;
      End
      Else If Copy(A, 1, 10) = '--include=' Then
      Begin
        If NIncl < 8 Then Inc(NIncl);
        Incl[NIncl] := Copy(A, 11, 255);
      End
      Else If Copy(A, 1, 10) = '--exclude=' Then
      Begin
        If NExcl < 8 Then Inc(NExcl);
        Excl[NExcl] := Copy(A, 11, 255);
      End
      Else If Copy(A, 1, 14) = '--exclude-dir=' Then
      Begin
        If NExclDir < 8 Then Inc(NExclDir);
        ExclDir[NExclDir] := Copy(A, 15, 255);
      End
      Else If A = '--help' Then Usage
      Else If A[2] = '-' Then Usage
      Else
      Begin
        J := 2;
        While J <= Length(A) Do
        Begin
          Case A[J] Of
            'E' : Ere := True;
            'F' : Fixed := True;
            'G' : Ere := False;
            'P' : Ere := True;
            'i', 'y' : Icase := True;
            'v' : Invert := True;
            'w' : WordM := True;
            'x' : LineM := True;
            'c' : CountM := True;
            'l' : ListM := True;
            'L' : ListN := True;
            'o' : OnlyM := True;
            'q' : Quiet := True;
            's' : NoMsg := True;
            'n' : NumM := True;
            'b' : ByteM := True;
            'H' : WithName := True;
            'h' : NoName := True;
            'r', 'R' : Recurse := True;
            'a' : TextM := True;
            'z' : Sep := #0;
            'I', 'U' : ;
            'e', 'f', 'm', 'A', 'B', 'C', 'd' :
              Begin
                If J < Length(A) Then Val1 := Copy(A, J + 1, 255)
                Else
                Begin
                  Inc(I);
                  If I >= NArg Then Usage;
                  Val1 := SysArgStr(I);
                End;
                Case A[J] Of
                  'e' : Begin
                          Inc(NFiles);
                          Files[NFiles] := 'e' + Val1;
                        End;
                  'f' : Begin
                          Inc(NFiles);
                          Files[NFiles] := 'f' + Val1;
                        End;
                  'm' : MaxCount := NumArg(Val1);
                  'A' : After := NumArg(Val1);
                  'B' : Before := NumArg(Val1);
                  'C' : Begin
                          After := NumArg(Val1);
                          Before := After;
                        End;
                  'd' : If Val1 = 'recurse' Then Recurse := True;
                End;
                J := Length(A);
              End;
            '0'..'9' :
              Begin
                V := 0;
                While (J <= Length(A)) And (A[J] >= '0') And
                      (A[J] <= '9') Do
                Begin
                  V := V * 10 + Ord(A[J]) - 48;
                  Inc(J);
                End;
                Dec(J);
                After := V;
                Before := V;
              End;
          Else
            Usage;
          End;
          Inc(J);
        End;
      End;
    End
    Else
    Begin
      Inc(NFiles);
      Files[NFiles] := 'F' + A;
    End;
    Inc(I);
  End;
  { motifs : -e et -f, sinon premier argument }
  For I := 1 To NFiles Do
    If Files[I][1] = 'e' Then
    Begin
      HavePat := True;
      AddPatLines(Copy(Files[I], 2, 255));
    End
    Else If Files[I][1] = 'f' Then
    Begin
      HavePat := True;
      ReadPatFile(Copy(Files[I], 2, 255));
    End;
  { fichiers a lire (ceux qui ne sont pas des options -e/-f) }
  J := 0;
  For I := 1 To NFiles Do
    If Files[I][1] = 'F' Then
    Begin
      If (Not HavePat) And (J = 0) Then
      Begin
        HavePat := True;
        AddPatLines(Copy(Files[I], 2, 255));
        J := -1;
      End
      Else
      Begin
        If J = -1 Then J := 0;
        Inc(J);
        PatText[J] := Copy(Files[I], 2, 255);
      End;
    End;
  If Not HavePat Then Usage;
  { liste finale de fichiers dans PatText[1..J] }
  If J < 0 Then J := 0;
  If (J > 1) Or Recurse Then WithName := True;
  If NoName Then WithName := False;
  If (J = 0) And (Not Recurse) Then DoPath('-', True)
  Else If J = 0 Then
  Begin
    WithName := True;
    DoPath('.', True);
  End
  Else
    For I := 1 To J Do DoPath(PatText[I], True);
  Flush;
  SysExit(Status);
End.
