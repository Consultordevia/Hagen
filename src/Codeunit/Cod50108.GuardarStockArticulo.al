/// <summary>
/// REQ-004877 - Guarda en la ficha del artículo el stock y las fechas que calcula la cola
/// «Automaticos stock hagen» (50025).
///
/// Antes se guardaba la copia leída por el bucle y, si alguien había tocado la ficha entretanto,
/// BC daba error y la cola entera se paraba. Aquí se vuelve a leer. Si la ficha ha cambiado desde
/// que se leyó, no se escribe: el cálculo puede llevar datos viejos, y la pasada siguiente lo rehace.
///
/// Uso: una función Preparar..., HayCambios y, si los hay, Run con el artículo leído por el bucle.
/// </summary>
codeunit 50108 GuardarStockArticulo
{
    TableNo = Item;

    trigger OnRun()
    var
        Item: Record Item;
    begin
        Item.ReadIsolation := IsolationLevel::UpdLock;
        if not Item.Get(Rec."No.") then
            exit;
        if Item.SystemRowVersion <> Rec.SystemRowVersion then
            exit;
        Aplicar(Item);
        Item.Modify();
    end;

    var
        EsWeb: Boolean;
        MarcarActualizarWeb: Boolean;
        StockHagen: Decimal;
        StockWeb: Decimal;
        FechaDisponible: Date;
        FechaPicking: Date;

    /// <summary>AvisarWeb: si el stock cambia, marca además «Actualizar WEB».</summary>
    procedure PrepararStockHagen(NuevoStock: Decimal; AvisarWeb: Boolean)
    begin
        EsWeb := false;
        StockHagen := NuevoStock;
        MarcarActualizarWeb := AvisarWeb;
    end;

    procedure PrepararWeb(NuevoStock: Decimal; NuevaFechaDisponible: Date; NuevaFechaPicking: Date)
    begin
        EsWeb := true;
        StockWeb := NuevoStock;
        FechaDisponible := NuevaFechaDisponible;
        FechaPicking := NuevaFechaPicking;
    end;

    /// <summary>Falso si la ficha ya tiene lo calculado: así no se toca ni se bloquea sin motivo.</summary>
    procedure HayCambios(var Item: Record Item): Boolean
    begin
        if EsWeb then
            exit((Item."Stock para la web" <> StockWeb) or (Item."Fecha disponible Web" <> FechaDisponible) or (Item."Fecha en picking" <> FechaPicking));
        exit(Item."Stock en HAGEN" <> StockHagen);
    end;

    local procedure Aplicar(var Item: Record Item)
    begin
        if EsWeb then begin
            Item."Stock para la web" := StockWeb;
            Item."Fecha disponible Web" := FechaDisponible;
            Item."Fecha en picking" := FechaPicking;
            exit;
        end;
        if MarcarActualizarWeb and (Item."Stock en HAGEN" <> StockHagen) then
            Item."Actualizar WEB" := true;
        Item."Stock en HAGEN" := StockHagen;
    end;
}
