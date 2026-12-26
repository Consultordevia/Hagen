/// <summary>
/// REQ-005024 - Borra por lotes los correos enviados desde BC más antiguos que el plazo
/// (3 meses por defecto).
///
/// BC guarda una copia de cada correo que envía (tabla 8889 "Sent Email") con su mensaje
/// y sus adjuntos, y no la borra nunca. En ROLF C HAGEN ESPAÑA eran ~83.000 correos y la
/// mayor parte de Tenant Media. La directiva de retención estándar sobre la tabla 8889
/// intenta borrarlo todo en una sola transacción: en el Sandbox, el 19-dic-2026, estuvo
/// 5 h 30 min, falló por conectividad de la base de datos y no borró nada.
///
/// Esta codeunit hace lo mismo en lotes pequeños con COMMIT tras cada lote, y para sola
/// al llegar al máximo de correos o de minutos de la ejecución. Si una ejecución se corta,
/// lo ya borrado queda borrado y la siguiente sigue donde lo dejó.
///
/// Al borrar el "Sent Email", el propio System Application (codeunit 8905
/// "Email Message Impl.", OnAfterDeleteSentEmail) borra su "Email Message" y sus
/// adjuntos si ya nadie más los usa.
///
/// Se programa en la cola de proyectos. Parámetros opcionales en "Cadena parámetros",
/// separados por ';':  MESES=3;LOTE=100;MAXIMO=20000;MINUTOS=60
///   MESES   correos enviados hace más de N meses (mínimo 1)
///   LOTE    correos por transacción
///   MAXIMO  correos como máximo en una ejecución
///   MINUTOS minutos como máximo en una ejecución
/// </summary>
codeunit 50107 "Limpieza correos enviados"
{
    TableNo = "Job Queue Entry";
    Permissions = tabledata "Sent Email" = rd;

    var
        Meses: Integer;
        TamanoLote: Integer;
        MaximoPorEjecucion: Integer;
        MinutosMaximos: Integer;
        ParametroNoValidoErr: Label 'El parámetro «%1» de la limpieza de correos enviados no es válido. Formato: MESES=3;LOTE=100;MAXIMO=20000;MINUTOS=60', Comment = '%1 = parte de la cadena de parámetros que no se entiende';
        MesesMinimoErr: Label 'MESES tiene que ser 1 o más: la limpieza de correos enviados no borra correos del último mes.';

    trigger OnRun()
    begin
        LeerParametros(Rec."Parameter String");
        BorrarCorreosAntiguos();
    end;

    /// <summary>
    /// Borra los correos enviados anteriores al corte, en lotes con COMMIT.
    /// Devuelve cuántos ha borrado en esta ejecución.
    /// </summary>
    procedure BorrarCorreosAntiguos() Borrados: Integer
    var
        SentEmail: Record "Sent Email";
        Corte: DateTime;
        Inicio: DateTime;
        EnLote: Integer;
    begin
        if Meses = 0 then
            ValoresPorDefecto();

        Corte := CreateDateTime(CalcDate(StrSubstNo('<-%1M>', Meses), Today()), 0T);
        Inicio := CurrentDateTime();

        // "Date Time Sent" es interno del System Application: desde una extensión solo
        // se ve SystemCreatedAt, que es el campo que usa también la directiva de retención.
        SentEmail.SetFilter(SystemCreatedAt, '<%1', Corte);
        SentEmail.SetLoadFields(SystemCreatedAt);

        // El tiempo se mira en cada correo, no solo entre lotes: en el Sandbox hubo lotes
        // de 500 que pasaron de 1,5 a más de 20 minutos, y un lote lento no puede
        // saltarse el límite de la ejecución.
        while Borrados < MaximoPorEjecucion do begin
            if not SentEmail.FindSet() then
                exit(Borrados);
            EnLote := 0;
            repeat
                SentEmail.Delete(true);
                EnLote += 1;
                Borrados += 1;
            until (SentEmail.Next() = 0) or (EnLote >= TamanoLote) or (Borrados >= MaximoPorEjecucion) or TiempoAgotado(Inicio);
            Commit();
            if TiempoAgotado(Inicio) then
                exit(Borrados);
        end;
    end;

    local procedure TiempoAgotado(Inicio: DateTime): Boolean
    begin
        exit((CurrentDateTime() - Inicio) > MinutosMaximos * 60000);
    end;

    /// <summary>
    /// Para usarla fuera de la cola (pruebas): fija los valores en vez de leerlos.
    /// </summary>
    procedure Configurar(NuevosMeses: Integer; NuevoLote: Integer; NuevoMaximo: Integer; NuevosMinutos: Integer)
    begin
        ValoresPorDefecto();
        if NuevosMeses <> 0 then
            Meses := NuevosMeses;
        if NuevoLote > 0 then
            TamanoLote := NuevoLote;
        if NuevoMaximo > 0 then
            MaximoPorEjecucion := NuevoMaximo;
        if NuevosMinutos > 0 then
            MinutosMaximos := NuevosMinutos;
        if Meses < 1 then
            Error(MesesMinimoErr);
    end;

    local procedure ValoresPorDefecto()
    begin
        Meses := 3;
        TamanoLote := 100;
        MaximoPorEjecucion := 20000;
        MinutosMaximos := 60;
    end;

    local procedure LeerParametros(Cadena: Text)
    var
        Partes: List of [Text];
        Parte: Text;
        Clave: Text;
        Valor: Integer;
        PosIgual: Integer;
    begin
        ValoresPorDefecto();
        Partes := Cadena.Split(';');
        foreach Parte in Partes do begin
            Parte := Parte.Trim();
            if Parte <> '' then begin
                PosIgual := Parte.IndexOf('=');
                if PosIgual < 2 then
                    Error(ParametroNoValidoErr, Parte);
                Clave := UpperCase(Parte.Substring(1, PosIgual - 1).Trim());
                if not Evaluate(Valor, Parte.Substring(PosIgual + 1).Trim()) then
                    Error(ParametroNoValidoErr, Parte);
                if Valor <= 0 then
                    Error(ParametroNoValidoErr, Parte);
                case Clave of
                    'MESES':
                        Meses := Valor;
                    'LOTE':
                        TamanoLote := Valor;
                    'MAXIMO':
                        MaximoPorEjecucion := Valor;
                    'MINUTOS':
                        MinutosMaximos := Valor;
                    else
                        Error(ParametroNoValidoErr, Parte);
                end;
            end;
        end;
        if Meses < 1 then
            Error(MesesMinimoErr);
    end;
}
