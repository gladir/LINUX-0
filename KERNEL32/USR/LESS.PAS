{ @author: Sylvain Maltais (support@gladir.com)
  @created: 2026
  @website(https://www.gladir.com/linux-0)
  @abstract(Target: LPC -3X)
  @description: /bin/less et /bin/more : pagineur. Lit des fichiers ou
      l'entree standard (le clavier est alors lu sur /dev/tty). Commandes :
      espace f ^F PgDn, b ^B PgUp, d u, j k Entree fleches, g G Ng, p N%,
      / ? n N (expressions regulieres, motifs mis en relief), -N -S -i,
      = (position), v (edition par vi), :n :p (fichiers), h (aide), q.
      more quitte a la fin du dernier fichier. Sortie non terminal : cat.
      Limites : 16 Mo, 400000 lignes (le reste est ignore).
}

Program LESS;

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
  BufMax = 16777216;
  MaxLn = 400000;
  K_UP = 256; K_DOWN = 257; K_RIGHT = 258; K_LEFT = 259; K_HOME = 260;
  K_END = 261; K_PGUP = 262; K_PGDN = 263;
  Help : Array[1..5] Of PChar = (
    'SPC f b d u j k g G / ? n N -N = v q : page, ligne, recherche, quitter',
    'SPC f b d u j k g G / ? n N -N = v q : page, line, search, quit',
    'SPC f b d u j k g G / ? n N -N = v q : Seite, Zeile, Suche, Ende',
    'SPC f b d u j k g G / ? n N -N = v q : pagina, linea, buscar, salir',
    'SPC f b d u j k g G / ? n N -N = v q : pagina, riga, cerca, esci');

Var
  Buf : Array[0..BufMax] Of Byte;
  BLen : LongInt;
  Starts : Array[0..MaxLn] Of LongInt;
  NLn : LongInt;
  Top, Rows, Cols : LongInt;
  Files : Array[1..64] Of String;
  NFiles, CurFile : LongInt;
  Name : String;
  IsMore, ShowNum, Chop, Icase, IsTty : Boolean;
  Tty : LongInt;
  Term, Saved : TSysTermios;
  HaveTerm : Boolean;
  Pat : String;
  PatDir : LongInt;
  SPr : LongInt;
  SOk : Boolean;
  Msg : String;
  OutS : String;
  Lang : LongInt;
  FromStdin : Boolean;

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

Procedure OFlush;
Begin
  If Length(OutS) > 0 Then SysPut(1, OutS);
  OutS := '';
End;

Procedure OPut(Const S : String);
Begin
  If Length(OutS) + Length(S) > 250 Then OFlush;
  OutS := OutS + S;
End;

Procedure Layout;
Var W : TSysWinSize;
Begin
  Rows := 24;
  Cols := 80;
  If SysGetWinSize(1, W) = 0 Then
    If (W.Row > 2) And (W.Col > 10) Then
    Begin
      Rows := W.Row;
      Cols := W.Col;
    End;
End;

{ ---------- chargement ---------- }

Procedure Index;
Var I : LongInt;
Begin
  NLn := 0;
  Starts[0] := 0;
  For I := 0 To BLen - 1 Do
    If Buf[I] = 10 Then
    Begin
      Inc(NLn);
      If NLn <= MaxLn Then Starts[NLn] := I + 1;
    End;
  If NLn > MaxLn Then NLn := MaxLn;
  If (BLen > 0) And (Buf[BLen - 1] <> 10) Then
  Begin
    Inc(NLn);
    Starts[NLn] := BLen + 1;
  End;
  { NLn = nombre de lignes ; ligne k (1..NLn) = Starts[k-1] .. Starts[k]-1 }
End;

Function LoadFd(Fd : LongInt) : Boolean;
Var N : LongInt;
Begin
  BLen := 0;
  Repeat
    N := SysRead(Fd, Buf[BLen], 65536);
    If N > 0 Then BLen := BLen + N;
  Until (N <= 0) Or (BLen + 65536 > BufMax);
  Index;
  LoadFd := True;
End;

Function LoadName(Const F : String) : Boolean;
Var Fd : LongInt;
Begin
  LoadName := False;
  Fd := SysOpen(F, O_RDONLY, 0);
  If Fd < 0 Then
  Begin
    Msg := F + ': ' + SysErrorText(SysErrno);
    Exit;
  End;
  LoadFd(Fd);
  SysClose(Fd);
  LoadName := True;
End;

{ ---------- texte d'une ligne ---------- }

Function LineStr(K : LongInt) : String;
Var I, E, N : LongInt; S : String;
Begin
  S := '';
  If (K < 1) Or (K > NLn) Then
  Begin
    LineStr := S;
    Exit;
  End;
  E := Starts[K] - 1;
  If E > BLen Then E := BLen;
  If (E > Starts[K - 1]) And (Buf[E - 1] = 10) Then Dec(E);
  N := 0;
  For I := Starts[K - 1] To E - 1 Do
    If N < 250 Then
    Begin
      S := S + Chr(Buf[I]);
      Inc(N);
    End;
  LineStr := S;
End;

{ largeur affichable d'un texte (sequences ESC [ ... m de largeur nulle) }
Function Render(Const S : String; Var Vis : LongInt) : String;
Var I, C : LongInt; R : String; B : Byte; InEsc : Boolean;
Begin
  R := '';
  C := 0;
  InEsc := False;
  For I := 1 To Length(S) Do
  Begin
    B := Ord(S[I]);
    If InEsc Then
    Begin
      R := R + Chr(B);
      If ((B >= 64) And (B <= 126)) And (B <> 91) Then InEsc := False;
    End
    Else If B = 27 Then
    Begin
      InEsc := True;
      R := R + Chr(B);
    End
    Else If B = 9 Then
    Begin
      Repeat
        R := R + ' ';
        Inc(C);
      Until (C And 7) = 0;
    End
    Else If B = 13 Then
    Else If (B < 32) Or (B = 127) Then
    Begin
      R := R + '^' + Chr(B Xor 64);
      C := C + 2;
    End
    Else
    Begin
      R := R + Chr(B);
      If (B And $C0) <> $80 Then Inc(C);
    End;
  End;
  Vis := C;
  Render := R;
End;

{ nombre de rangees ecran de la ligne K }
Function RowsOf(K : LongInt) : LongInt;
Var V : LongInt; R : String;
Begin
  If Chop Then
  Begin
    RowsOf := 1;
    Exit;
  End;
  R := Render(LineStr(K), V);
  If ShowNum Then V := V + 7;
  If V <= Cols Then RowsOf := 1 Else RowsOf := (V + Cols - 1) Div Cols;
End;

{ met en relief les correspondances du motif dans le texte rendu }
Function Highlight(Const R : String) : String;
Var Res : String; P, S, E : LongInt; Tmp : String;
Begin
  If (Pat = '') Or (Not SOk) Then
  Begin
    Highlight := R;
    Exit;
  End;
  Tmp := R;
  Res := '';
  P := 0;
  While P <= Length(Tmp) Do
  Begin
    If Not ReSearch(SPr, LongInt(@Tmp[1]), Length(Tmp), P, False) Then Break;
    S := ReCap[0];
    E := ReCap[1];
    If E = S Then Break;
    Res := Res + Copy(Tmp, P + 1, S - P) + #27 + '[7m' +
           Copy(Tmp, S + 1, E - S) + #27 + '[27m';
    P := E;
  End;
  Highlight := Res + Copy(Tmp, P + 1, 255);
End;

Function Percent : LongInt;
Var L : LongInt;
Begin
  L := Top + Rows - 2;
  If L >= NLn Then Percent := 100
  Else If NLn = 0 Then Percent := 100
  Else Percent := L * 100 Div NLn;
End;

Function LastTop : LongInt;
Var K, R, T : LongInt;
Begin
  { premiere ligne telle que les lignes suivantes tiennent dans l'ecran }
  R := 0;
  K := NLn;
  While (K >= 1) And (R + RowsOf(K) <= Rows - 1) Do
  Begin
    R := R + RowsOf(K);
    Dec(K);
  End;
  T := K + 1;
  If T < 1 Then T := 1;
  LastTop := T;
End;

Procedure Draw;
Var
  R, K, V, Used, Part : LongInt;
  S, T, Pre, St : String;
Begin
  Layout;
  OPut(#27 + '[H');
  Used := 0;
  K := Top;
  While (Used < Rows - 1) And (K <= NLn) Do
  Begin
    S := Render(LineStr(K), V);
    Pre := '';
    If ShowNum Then
    Begin
      Pre := NumS(K);
      While Length(Pre) < 6 Do Pre := ' ' + Pre;
      Pre := Pre + ' ';
    End;
    S := Highlight(S);
    If Chop Then
    Begin
      OPut(Pre + S + #27 + '[K'#13#10);
      Inc(Used);
    End
    Else
    Begin
      OPut(Pre + S + #27 + '[K'#13#10);
      Used := Used + RowsOf(K);
    End;
    Inc(K);
  End;
  While Used < Rows - 1 Do
  Begin
    OPut('~' + #27 + '[K'#13#10);
    Inc(Used);
  End;
  If Msg <> '' Then St := Msg
  Else If NLn = 0 Then St := '(END)'
  Else If Top + Rows - 2 >= NLn Then
  Begin
    If IsMore Then St := '--More--(100%)' Else St := '(END)';
  End
  Else If IsMore Then St := '--More--(' + NumS(Percent) + '%)'
  Else St := Name + ' lines ' + NumS(Top) + '-' + NumS(Top + Rows - 2) +
             '/' + NumS(NLn) + ' ' + NumS(Percent) + '%';
  If Length(St) > Cols - 1 Then St := Copy(St, 1, Cols - 1);
  OPut(#27 + '[7m' + St + #27 + '[m' + #27 + '[K');
  OFlush;
  Msg := '';
End;

{ ---------- entree ---------- }

Function RawKey : LongInt;
Var B : Byte; N : LongInt;
Begin
  N := SysRead(Tty, B, 1);
  If N <= 0 Then RawKey := -1 Else RawKey := B;
End;

Function MoreIn(Ms : LongInt) : Boolean;
Var Pf : Array[0..1] Of LongInt;
Begin
  Pf[0] := Tty;
  Pf[1] := 1;
  MoreIn := SysPoll(LongInt(@Pf), 1, Ms) > 0;
End;

Function GetKey : LongInt;
Var C, D, E : LongInt;
Begin
  C := RawKey;
  If C = 27 Then
    If MoreIn(40) Then
    Begin
      D := RawKey;
      If (D = 91) Or (D = 79) Then
      Begin
        E := RawKey;
        Case E Of
          65 : C := K_UP;
          66 : C := K_DOWN;
          67 : C := K_RIGHT;
          68 : C := K_LEFT;
          72 : C := K_HOME;
          70 : C := K_END;
          53 : Begin RawKey; C := K_PGUP; End;
          54 : Begin RawKey; C := K_PGDN; End;
          49, 55 : Begin RawKey; C := K_HOME; End;
          52, 56 : Begin RawKey; C := K_END; End;
        End;
      End;
    End;
  GetKey := C;
End;

Function ReadLine(Const Prompt : String; Var S : String) : Boolean;
Var C : LongInt;
Begin
  S := '';
  ReadLine := False;
  While True Do
  Begin
    OPut(#27 + '[' + NumS(Rows) + ';1H' + #27 + '[K' + Prompt + S);
    OFlush;
    C := GetKey;
    If (C = 13) Or (C = 10) Then
    Begin
      ReadLine := True;
      Exit;
    End;
    If (C = 27) Or (C = 3) Or (C < 0) Then Exit;
    If (C = 8) Or (C = 127) Then
    Begin
      If S = '' Then Exit;
      Delete(S, Length(S), 1);
    End
    Else If (C >= 32) And (C < 256) And (Length(S) < 200) Then S := S + Chr(C);
  End;
End;

{ ---------- recherche ---------- }

Function Compile : Boolean;
Begin
  SPr := ReCompile(Pat, False, Icase);
  SOk := SPr >= 0;
  Compile := SOk;
End;

Function Search(From, Dir : LongInt) : Boolean;
Var K : LongInt; S : String;
Begin
  Search := False;
  If (Pat = '') Or (Not Compile) Then Exit;
  K := From;
  While (K >= 1) And (K <= NLn) Do
  Begin
    S := LineStr(K);
    If Length(S) > 0 Then
    Begin
      If ReSearch(SPr, LongInt(@S[1]), Length(S), 0, False) Then
      Begin
        Top := K;
        Search := True;
        Exit;
      End;
    End
    Else If ReSearch(SPr, LongInt(@S), 0, 0, False) Then
    Begin
      Top := K;
      Search := True;
      Exit;
    End;
    K := K + Dir;
  End;
End;

{ ---------- fichiers ---------- }

Procedure OpenCur;
Begin
  If FromStdin Then
  Begin
    Name := '(stdin)';
    Exit;
  End;
  Name := Files[CurFile];
  If Not LoadName(Name) Then
  Begin
    BLen := 0;
    NLn := 0;
  End;
  Top := 1;
End;

Procedure Edit;
Var Pid, St : LongInt;
Begin
  If FromStdin Then Exit;
  SysTcSetAttr(Tty, 1, Saved);
  OPut(#27 + '[?1049l');
  OFlush;
  Pid := SysFork;
  If Pid = 0 Then
  Begin
    SysArgReset;
    SysArgAdd('vi');
    SysArgAdd('+' + NumS(Top));
    SysArgAdd(Name);
    SysEnvInherit;
    SysArgExec('/bin/vi');
    SysExit(127);
  End;
  SysWaitPid(Pid, St, 0);
  SysTcSetAttr(Tty, 1, Term);
  OPut(#27 + '[?1049h');
  LoadName(Name);
End;

Procedure CatAll;
Var I, N, Fd : LongInt; B : Array[0..8191] Of Byte;
Begin
  If NFiles = 0 Then
  Begin
    Repeat
      N := SysRead(0, B, 8192);
      If N > 0 Then SysWrite(1, B, N);
    Until N <= 0;
    Exit;
  End;
  For I := 1 To NFiles Do
  Begin
    Fd := SysOpen(Files[I], O_RDONLY, 0);
    If Fd < 0 Then
      SysPut(2, 'less: ' + Files[I] + ': ' + SysErrorText(SysErrno) + #10)
    Else
    Begin
      Repeat
        N := SysRead(Fd, B, 8192);
        If N > 0 Then SysWrite(1, B, N);
      Until N <= 0;
      SysClose(Fd);
    End;
  End;
End;

Procedure Fwd(N : LongInt);
Var T : LongInt;
Begin
  T := LastTop;
  If Top + N <= T Then Top := Top + N
  Else Top := T;
  If Top < 1 Then Top := 1;
End;

Var
  I, C, Cnt, K, Code : LongInt;
  A, S : String;
  Quit, HasCnt : Boolean;
  Prog : String;
BEGIN
  Lang := SysLang;
  If (Lang < 1) Or (Lang > 5) Then Lang := 1;
  Prog := SysArgStr(0);
  While Pos('/', Prog) > 0 Do Prog := Copy(Prog, Pos('/', Prog) + 1, 255);
  IsMore := Prog = 'more';
  ShowNum := False;
  Chop := False;
  Icase := False;
  NFiles := 0;
  PatDir := 1;
  For I := 1 To SysArgCount - 1 Do
  Begin
    A := SysArgStr(I);
    If (A = '--help') Or (A = '/?') Then
    Begin
      SysPut(1, 'Usage: ' + Prog + ' [-NSi] [+/pattern] [file...]' + #10);
      SysExit(0);
    End
    Else If (Length(A) > 1) And (A[1] = '-') Then
    Begin
      For K := 2 To Length(A) Do
        Case A[K] Of
          'N' : ShowNum := True;
          'S' : Chop := True;
          'i', 'I' : Icase := True;
        End;
    End
    Else If (Length(A) > 2) And (A[1] = '+') And (A[2] = '/') Then
      Pat := Copy(A, 3, 255)
    Else If NFiles < 64 Then
    Begin
      Inc(NFiles);
      Files[NFiles] := A;
    End;
  End;
  IsTty := SysIsATty(1);
  FromStdin := NFiles = 0;
  If (Not IsTty) Or ((Not SysIsATty(0)) And FromStdin And False) Then
  Begin
    CatAll;
    SysExit(0);
  End;
  { clavier : /dev/tty, sinon l'entree standard }
  Tty := 0;
  If Not SysIsATty(0) Then
  Begin
    Tty := SysOpen('/dev/tty', O_RDWR, 0);
    If Tty < 0 Then
    Begin
      CatAll;
      SysExit(0);
    End;
  End;
  If FromStdin Then
  Begin
    LoadFd(0);
    Name := '(stdin)';
  End
  Else
  Begin
    CurFile := 1;
    OpenCur;
  End;
  Top := 1;
  HaveTerm := SysTcGetAttr(Tty, Saved) = 0;
  Term := Saved;
  Term.LFlag := Term.LFlag And Not (TTY_ICANON Or TTY_ECHO Or TTY_ISIG Or
                                    TTY_IEXTEN);
  Term.IFlag := Term.IFlag And Not (TTY_ICRNL Or TTY_IXON);
  Term.CC[TTY_VMIN] := 1;
  Term.CC[TTY_VTIME] := 0;
  If HaveTerm Then SysTcSetAttr(Tty, 1, Term);
  If Not IsMore Then OPut(#27 + '[?1049h');
  Layout;
  If Pat <> '' Then
  Begin
    Search(1, 1);
  End;
  Quit := False;
  While Not Quit Do
  Begin
    If Top > NLn Then Top := NLn;
    If Top < 1 Then Top := 1;
    Draw;
    Cnt := 0;
    HasCnt := False;
    C := GetKey;
    While (C >= Ord('0')) And (C <= Ord('9')) Do
    Begin
      Cnt := Cnt * 10 + C - 48;
      HasCnt := True;
      C := GetKey;
    End;
    If Not HasCnt Then Cnt := 1;
    Case C Of
      Ord(' '), Ord('f'), 6, K_PGDN, 22 :
        Begin
          If IsMore And (Top + Rows - 2 >= NLn) Then
          Begin
            If (Not FromStdin) And (CurFile < NFiles) Then
            Begin
              Inc(CurFile);
              OpenCur;
            End
            Else Quit := True;
          End
          Else Fwd((Rows - 1) * Cnt);
        End;
      13, 10, Ord('j'), 14, K_DOWN, Ord('e'), 5 :
        Begin
          If IsMore And (Top + Rows - 2 >= NLn) Then Quit := True
          Else Fwd(Cnt);
        End;
      Ord('b'), 2, K_PGUP, 27 + 1000 :
        Begin
          Top := Top - (Rows - 1) * Cnt;
          If Top < 1 Then Top := 1;
        End;
      Ord('k'), 16, K_UP, Ord('y'), 25 :
        Begin
          Top := Top - Cnt;
          If Top < 1 Then Top := 1;
        End;
      Ord('d'), 4 : Fwd(((Rows - 1) Div 2) * Cnt);
      Ord('u'), 21 :
        Begin
          Top := Top - ((Rows - 1) Div 2) * Cnt;
          If Top < 1 Then Top := 1;
        End;
      Ord('g'), Ord('<'), K_HOME :
        Begin
          If HasCnt Then Top := Cnt Else Top := 1;
        End;
      Ord('G'), Ord('>'), K_END :
        Begin
          If HasCnt Then Top := Cnt Else Top := LastTop;
        End;
      Ord('p'), Ord('%') :
        Begin
          If HasCnt Then Top := (NLn * Cnt) Div 100 + 1;
        End;
      Ord('/'), Ord('?') :
        Begin
          If C = Ord('/') Then K := 1 Else K := -1;
          If ReadLine(Chr(C), S) Then
          Begin
            If S <> '' Then Pat := S;
            PatDir := K;
            If Not Search(Top + K, K) Then Msg := 'Pattern not found';
          End;
        End;
      Ord('n'), Ord('N') :
        Begin
          K := PatDir;
          If C = Ord('N') Then K := -K;
          If Not Search(Top + K, K) Then Msg := 'Pattern not found';
        End;
      Ord('-') :
        Begin
          C := GetKey;
          If C = Ord('N') Then ShowNum := Not ShowNum
          Else If C = Ord('S') Then Chop := Not Chop
          Else If C = Ord('i') Then Icase := Not Icase;
        End;
      Ord('='), 7 :
        Msg := Name + ' lines ' + NumS(Top) + '-' + NumS(Top + Rows - 2) +
               '/' + NumS(NLn) + ' ' + NumS(Percent) + '%';
      Ord('v') : Edit;
      Ord('h'), Ord('H') : Msg := PS(Help[Lang]);
      Ord('r'), 12 : ;
      Ord(':') :
        Begin
          C := GetKey;
          If (C = Ord('n')) And (Not FromStdin) And (CurFile < NFiles) Then
          Begin
            Inc(CurFile);
            OpenCur;
          End
          Else If (C = Ord('p')) And (Not FromStdin) And (CurFile > 1) Then
          Begin
            Dec(CurFile);
            OpenCur;
          End
          Else If C = Ord('q') Then Quit := True;
        End;
      Ord('q'), Ord('Q'), 3, -1 : Quit := True;
      Ord('Z') :
        Begin
          C := GetKey;
          If C = Ord('Z') Then Quit := True;
        End;
    End;
  End;
  If Not IsMore Then OPut(#27 + '[?1049l')
  Else OPut(#27 + '[' + NumS(Rows) + ';1H' + #27 + '[K');
  OFlush;
  If HaveTerm Then SysTcSetAttr(Tty, 1, Saved);
END.
