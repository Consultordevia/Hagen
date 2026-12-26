codeunit 50200 "Hagen Prepago Mgt."
{
    var
        CobroRepetidoErr: Label 'El pedido %1 ya tiene registrado un cobro con la referencia %2.', Comment = '%1 = nº de pedido, %2 = referencia del cobro';
        CobroYaAplicadoErr: Label 'El asiento del cobro ya está aplicado y no puede anularse directamente.';

    procedure RegisterPayment(var PrepagoPedido: Record "Hagen Prepago Pedido")
    var
        GenJnlLine: Record "Gen. Journal Line";
        GenJnlPostLine: Codeunit "Gen. Jnl.-Post Line";
        SalesHeader: Record "Sales Header";
        CustLedgerEntry: Record "Cust. Ledger Entry";
        SourceCodeSetup: Record "Source Code Setup";
        SalesSetup: Record "Sales & Receivables Setup";
        MaxEntryNo: Integer;
    begin
        PrepagoPedido.TestField("Sales Order No.");
        PrepagoPedido.TestField(Amount);
        PrepagoPedido.TestField("Posting Date");

        if PrepagoPedido.Status <> PrepagoPedido.Status::Pendiente then
            Error('Este pago ya fue registrado. Estado actual: %1.', PrepagoPedido.Status);

        if PrepagoPedido."Invoice to Other Customer" then
            PrepagoPedido.TestField("Invoice Customer No.");

        SalesHeader.Get(SalesHeader."Document Type"::Order, PrepagoPedido."Sales Order No.");

        // REQ-004753: un pedido admite varios cobros. Solo se rechaza si apunta a un documento ajeno a sus cobros.
        if (SalesHeader."Applies-to Doc. No." <> '') and (SalesHeader."Applies-to Doc. No." <> PrepagoPedido."Document No.") then
            if not EsCobroDelPedido(SalesHeader."No.", SalesHeader."Applies-to Doc. No.") then
                Error('El pedido ya tiene un documento de aplicación asignado (%1). Revise antes de continuar.',
                    SalesHeader."Applies-to Doc. No.");

        SourceCodeSetup.Get();

        // Capturar el último Nº de movimiento de cliente para encontrar el nuevo tras registrar
        CustLedgerEntry.Reset();
        if CustLedgerEntry.FindLast() then
            MaxEntryNo := CustLedgerEntry."Entry No.";

        // Asignar Nº documento si no se indicó
        if PrepagoPedido."Document No." = '' then
            PrepagoPedido."Document No." := SiguienteNoDocumento(PrepagoPedido."Sales Order No.")
        else
            if EsCobroDelPedido(PrepagoPedido."Sales Order No.", PrepagoPedido."Document No.") then
                Error(CobroRepetidoErr, PrepagoPedido."Sales Order No.", PrepagoPedido."Document No.");

        // Construir la línea de diario y registrar
        GenJnlLine.Init();
        GenJnlLine."Line No." := 10000;
        GenJnlLine."Posting Date" := PrepagoPedido."Posting Date";
        GenJnlLine."Document Type" := GenJnlLine."Document Type"::Payment;
        GenJnlLine."Document No." := PrepagoPedido."Document No.";
        GenJnlLine."External Document No." := PrepagoPedido."Sales Order No.";
        GenJnlLine.Description :=
            CopyStr('Prepago Ped. ' + PrepagoPedido."Sales Order No.", 1, MaxStrLen(GenJnlLine.Description));
        PrepagoPedido.TestField("Company Bank Account No.");
        GenJnlLine."Source Code" := SourceCodeSetup."Sales Entry Application";
        GenJnlLine."Account Type" := GenJnlLine."Account Type"::"Bank Account";
        GenJnlLine.Validate("Account No.", PrepagoPedido."Company Bank Account No.");
        GenJnlLine."Bal. Account Type" := GenJnlLine."Bal. Account Type"::Customer;
        GenJnlLine.Validate("Bal. Account No.", GetBillingCustomerNo(PrepagoPedido, SalesHeader."Sell-to Customer No."));
        GenJnlLine.Validate(Amount, PrepagoPedido.Amount);

        GenJnlPostLine.RunWithCheck(GenJnlLine);

        // Vincular el pago al pedido: BC aplicará automáticamente al facturar
        // REQ-004753: el pedido apunta a su primer cobro; si hay más, LiquidarTodosLosCobros los añade al facturar.
        if SalesHeader."Applies-to Doc. No." = '' then begin
            SalesHeader."Applies-to Doc. Type" := SalesHeader."Applies-to Doc. Type"::Payment;
            SalesHeader."Applies-to Doc. No." := PrepagoPedido."Document No.";
        end;

        SalesSetup.Get();
        if SalesSetup."Forma pago PAGADO" <> '' then begin
            // REQ-004753: se guarda la forma de pago que tenía, para devolverla si se anula el cobro.
            if SalesHeader."Payment Method Code" <> SalesSetup."Forma pago PAGADO" then
                PrepagoPedido."Forma Pago Anterior" := SalesHeader."Payment Method Code";
            SalesHeader."Payment Method Code" := SalesSetup."Forma pago PAGADO";
        end;

        SalesHeader.Modify();

        // Guardar el Nº de movimiento de cliente generado
        CustLedgerEntry.Reset();
        CustLedgerEntry.SetRange("Customer No.", GetBillingCustomerNo(PrepagoPedido, SalesHeader."Sell-to Customer No."));
        CustLedgerEntry.SetFilter("Entry No.", '>%1', MaxEntryNo);
        CustLedgerEntry.SetRange("Document No.", PrepagoPedido."Document No.");
        if CustLedgerEntry.FindFirst() then
            PrepagoPedido."Cust. Ledger Entry No." := CustLedgerEntry."Entry No.";

        PrepagoPedido.Status := PrepagoPedido.Status::Registrado;
        PrepagoPedido."User ID" := CopyStr(UserId(), 1, MaxStrLen(PrepagoPedido."User ID"));
        PrepagoPedido.Modify();

        Message('Cobro de %1 € registrado correctamente.\nEl pedido %2 puede confirmarse y facturarse.',
            PrepagoPedido.Amount, PrepagoPedido."Sales Order No.");
    end;

    procedure ReversePayment(var PrepagoPedido: Record "Hagen Prepago Pedido")
    var
        GenJnlLine: Record "Gen. Journal Line";
        GenJnlPostLine: Codeunit "Gen. Jnl.-Post Line";
        CustLedgerEntry: Record "Cust. Ledger Entry";
        SalesHeader: Record "Sales Header";
        SourceCodeSetup: Record "Source Code Setup";
    begin
        if PrepagoPedido.Status <> PrepagoPedido.Status::Registrado then
            Error('Solo se puede anular un pago en estado Registrado.');

        if not Confirm('¿Está seguro de que desea anular el cobro de %1 €?', false, PrepagoPedido.Amount) then
            exit;

        CustLedgerEntry.Get(PrepagoPedido."Cust. Ledger Entry No.");
        CustLedgerEntry.CalcFields("Original Amount", "Remaining Amount");
        if (not CustLedgerEntry.Open) or (CustLedgerEntry."Remaining Amount" <> CustLedgerEntry."Original Amount") then
            Error(CobroYaAplicadoErr);

        // Registrar el asiento inverso y aplicarlo contra el original.
        // REQ-004753: es un reembolso, porque BC no admite un pago de cliente con el signo cambiado. Lleva el nº
        // de movimiento del cobro para no repetirse, y liquida ese movimiento aunque otro tenga la misma referencia.
        SourceCodeSetup.Get();
        GenJnlLine.Init();
        GenJnlLine."Line No." := 10000;
        GenJnlLine."Posting Date" := WorkDate();
        GenJnlLine."Document Type" := GenJnlLine."Document Type"::Refund;
        GenJnlLine."Document No." := CopyStr('A-' + Format(CustLedgerEntry."Entry No.", 0, 9), 1, MaxStrLen(GenJnlLine."Document No."));
        GenJnlLine."External Document No." := PrepagoPedido."Sales Order No.";
        GenJnlLine.Description :=
            CopyStr('Anulación Prepago ' + PrepagoPedido."Sales Order No.", 1, MaxStrLen(GenJnlLine.Description));
        GenJnlLine."Source Code" := SourceCodeSetup."Sales Entry Application";
        GenJnlLine."Account Type" := GenJnlLine."Account Type"::"Bank Account";
        GenJnlLine.Validate("Account No.", PrepagoPedido."Company Bank Account No.");
        GenJnlLine."Bal. Account Type" := GenJnlLine."Bal. Account Type"::Customer;
        GenJnlLine.Validate("Bal. Account No.", CustLedgerEntry."Customer No.");
        GenJnlLine.Validate(Amount, -PrepagoPedido.Amount);
        GenJnlLine."Applies-to ID" := GenJnlLine."Document No.";
        CustLedgerEntry."Applies-to ID" := GenJnlLine."Applies-to ID";
        CustLedgerEntry."Amount to Apply" := CustLedgerEntry."Remaining Amount";
        Codeunit.Run(Codeunit::"Cust. Entry-Edit", CustLedgerEntry);

        GenJnlPostLine.RunWithCheck(GenJnlLine);

        // Limpiar el vínculo en el pedido de venta
        if SalesHeader.Get(SalesHeader."Document Type"::Order, PrepagoPedido."Sales Order No.") then begin
            if SalesHeader."Applies-to Doc. No." = PrepagoPedido."Document No." then begin
                SalesHeader."Applies-to Doc. Type" := SalesHeader."Applies-to Doc. Type"::" ";
                SalesHeader."Applies-to Doc. No." := OtroCobroRegistrado(PrepagoPedido);
                if SalesHeader."Applies-to Doc. No." <> '' then
                    SalesHeader."Applies-to Doc. Type" := SalesHeader."Applies-to Doc. Type"::Payment;
            end;
            DevolverFormaPago(SalesHeader, PrepagoPedido);
            SalesHeader.Modify();
        end;

        PrepagoPedido.Status := PrepagoPedido.Status::Pendiente;
        PrepagoPedido."Cust. Ledger Entry No." := 0;
        PrepagoPedido.Modify();
    end;

    procedure CheckPrepaymentRequired(var SalesHeader: Record "Sales Header")
    var
        Customer: Record Customer;
        PaymentMethod: Record "Payment Method";
        PrepagoPedido: Record "Hagen Prepago Pedido";
        RequierePrepago: Boolean;
    begin
        if Customer.Get(SalesHeader."Sell-to Customer No.") then
            if Customer."Requiere Prepago" then
                RequierePrepago := true;

        if PaymentMethod.Get(SalesHeader."Payment Method Code") then
            if PaymentMethod."Pago anticipado" then
                RequierePrepago := true;

        if not RequierePrepago then
            exit;

        PrepagoPedido.Reset();
        PrepagoPedido.SetRange("Sales Order No.", SalesHeader."No.");
        PrepagoPedido.SetRange(Status, PrepagoPedido.Status::Registrado);
        if PrepagoPedido.IsEmpty() then
            Error('El pedido %1 requiere pago anticipado registrado.\Utilice el botón "Registrar Pago Anticipado" antes de confirmar.',
                SalesHeader."No.");
    end;

    procedure EsPagoAnticipado(PaymentMethodCode: Code[10]): Boolean
    var
        PaymentMethod: Record "Payment Method";
    begin
        if PaymentMethodCode = '' then
            exit(false);
        if PaymentMethod.Get(PaymentMethodCode) then
            exit(PaymentMethod."Pago anticipado");
        exit(false);
    end;

    /// <summary>
    /// REQ-004753: con más de un cobro, la factura se liquida contra todos los que sigan abiertos.
    /// Se llama al preparar el apunte del cliente, dentro de la transacción del registro: si la
    /// factura falla, las marcas se deshacen con ella. Con un solo cobro no cambia nada.
    /// </summary>
    procedure LiquidarTodosLosCobros(SalesHeader: Record "Sales Header"; var GenJournalLine: Record "Gen. Journal Line")
    var
        PrepagoPedido: Record "Hagen Prepago Pedido";
        CustLedgerEntry: Record "Cust. Ledger Entry";
        HayCobrosAbiertos: Boolean;
    begin
        if SalesHeader."Applies-to Doc. Type" <> SalesHeader."Applies-to Doc. Type"::Payment then
            exit;
        if not TieneVariosCobros(SalesHeader."No.") then
            exit;
        // Alguien ha apuntado el pedido a otro documento a mano: se respeta.
        if not EsCobroDelPedido(SalesHeader."No.", SalesHeader."Applies-to Doc. No.") then
            exit;

        FiltrarCobros(PrepagoPedido, SalesHeader."No.");
        if PrepagoPedido.FindSet() then
            repeat
                if CustLedgerEntry.Get(PrepagoPedido."Cust. Ledger Entry No.") then
                    if CustLedgerEntry.Open and (CustLedgerEntry."Customer No." = SalesHeader."Bill-to Customer No.") then begin
                        CustLedgerEntry.CalcFields("Remaining Amount");
                        CustLedgerEntry."Applies-to ID" := SalesHeader."No.";
                        CustLedgerEntry."Amount to Apply" := CustLedgerEntry."Remaining Amount";
                        Codeunit.Run(Codeunit::"Cust. Entry-Edit", CustLedgerEntry);
                        HayCobrosAbiertos := true;
                    end;
            until PrepagoPedido.Next() = 0;

        GenJournalLine."Applies-to Doc. Type" := GenJournalLine."Applies-to Doc. Type"::" ";
        GenJournalLine."Applies-to Doc. No." := '';
        if HayCobrosAbiertos then
            GenJournalLine."Applies-to ID" := SalesHeader."No.";
    end;

    procedure UpdateStatusToApplied(SalesOrderNo: Code[20]; PostedInvoiceNo: Code[20])
    var
        PrepagoPedido: Record "Hagen Prepago Pedido";
    begin
        if TieneVariosCobros(SalesOrderNo) then begin
            MarcarCobrosAplicados(SalesOrderNo, PostedInvoiceNo);
            exit;
        end;

        PrepagoPedido.Reset();
        PrepagoPedido.SetRange("Sales Order No.", SalesOrderNo);
        PrepagoPedido.SetRange(Status, PrepagoPedido.Status::Registrado);
        if PrepagoPedido.FindFirst() then begin
            PrepagoPedido.Status := PrepagoPedido.Status::Aplicado;
            PrepagoPedido."Applied to Invoice No." := PostedInvoiceNo;
            PrepagoPedido.Modify();
        end;
    end;

    procedure GetDefaultBankAccount(CustomerNo: Code[20]): Code[20]
    var
        Customer: Record Customer;
    begin
        if Customer.Get(CustomerNo) then
            exit(Customer."Preferred Bank Account Code");
        exit('');
    end;

    procedure GetDefaultCompanyBankAccount(CustomerNo: Code[20]): Code[20]
    var
        Customer: Record Customer;
        SalesSetup: Record "Sales & Receivables Setup";
    begin
        if Customer.Get(CustomerNo) then
            if Customer."Banco Prepago Empresa" <> '' then
                exit(Customer."Banco Prepago Empresa");

        SalesSetup.Get();
        exit(SalesSetup."Banco Prepago");
    end;

    // Con varios cobros solo pasan a Aplicado los que la factura ha usado; el resto sigue Registrado.
    local procedure MarcarCobrosAplicados(SalesOrderNo: Code[20]; PostedInvoiceNo: Code[20])
    var
        PrepagoPedido: Record "Hagen Prepago Pedido";
        CustLedgerEntry: Record "Cust. Ledger Entry";
    begin
        PrepagoPedido.SetRange("Sales Order No.", SalesOrderNo);
        if PrepagoPedido.FindSet() then
            repeat
                if PrepagoPedido.Status = PrepagoPedido.Status::Registrado then
                    if CustLedgerEntry.Get(PrepagoPedido."Cust. Ledger Entry No.") then begin
                        CustLedgerEntry.CalcFields("Original Amount", "Remaining Amount");
                        if CustLedgerEntry."Remaining Amount" <> CustLedgerEntry."Original Amount" then begin
                            PrepagoPedido.Status := PrepagoPedido.Status::Aplicado;
                            PrepagoPedido."Applied to Invoice No." := PostedInvoiceNo;
                            PrepagoPedido.Modify();
                        end;
                    end;
            until PrepagoPedido.Next() = 0;
    end;

    // Cobros contabilizados del pedido, usados o no por una factura.
    local procedure FiltrarCobros(var PrepagoPedido: Record "Hagen Prepago Pedido"; SalesOrderNo: Code[20])
    begin
        PrepagoPedido.Reset();
        PrepagoPedido.SetRange("Sales Order No.", SalesOrderNo);
        PrepagoPedido.SetFilter(Status, '%1|%2', PrepagoPedido.Status::Registrado, PrepagoPedido.Status::Aplicado);
    end;

    local procedure TieneVariosCobros(SalesOrderNo: Code[20]): Boolean
    var
        PrepagoPedido: Record "Hagen Prepago Pedido";
    begin
        FiltrarCobros(PrepagoPedido, SalesOrderNo);
        exit(PrepagoPedido.Count() > 1);
    end;

    local procedure EsCobroDelPedido(SalesOrderNo: Code[20]; DocumentNo: Code[20]): Boolean
    var
        PrepagoPedido: Record "Hagen Prepago Pedido";
    begin
        FiltrarCobros(PrepagoPedido, SalesOrderNo);
        PrepagoPedido.SetRange("Document No.", DocumentNo);
        exit(not PrepagoPedido.IsEmpty());
    end;

    local procedure OtroCobroRegistrado(PrepagoAnulado: Record "Hagen Prepago Pedido"): Code[20]
    var
        PrepagoPedido: Record "Hagen Prepago Pedido";
    begin
        PrepagoPedido.SetRange("Sales Order No.", PrepagoAnulado."Sales Order No.");
        PrepagoPedido.SetRange(Status, PrepagoPedido.Status::Registrado);
        PrepagoPedido.SetFilter("Entry No.", '<>%1', PrepagoAnulado."Entry No.");
        if PrepagoPedido.FindFirst() then
            exit(PrepagoPedido."Document No.");
        exit('');
    end;

    // Sin ningún cobro vivo, el pedido deja de estar PAGADO: recupera la forma de pago que tenía antes de cobrarse
    // o, si no se guardó (cobros anteriores a la 1.0.0.1814), la de la ficha del cliente.
    local procedure DevolverFormaPago(var SalesHeader: Record "Sales Header"; PrepagoAnulado: Record "Hagen Prepago Pedido")
    var
        PrepagoPedido: Record "Hagen Prepago Pedido";
        Customer: Record Customer;
        SalesSetup: Record "Sales & Receivables Setup";
    begin
        SalesSetup.Get();
        if (SalesSetup."Forma pago PAGADO" = '') or (SalesHeader."Payment Method Code" <> SalesSetup."Forma pago PAGADO") then
            exit;

        FiltrarCobros(PrepagoPedido, SalesHeader."No.");
        PrepagoPedido.SetFilter("Entry No.", '<>%1', PrepagoAnulado."Entry No.");
        if not PrepagoPedido.IsEmpty() then
            exit;

        // La guarda el primer cobro del pedido, que puede haberse anulado antes que este.
        PrepagoPedido.Reset();
        PrepagoPedido.SetRange("Sales Order No.", SalesHeader."No.");
        PrepagoPedido.SetFilter("Forma Pago Anterior", '<>%1', '');
        if PrepagoPedido.FindLast() then
            SalesHeader."Payment Method Code" := PrepagoPedido."Forma Pago Anterior"
        else
            if Customer.Get(SalesHeader."Sell-to Customer No.") then
                SalesHeader."Payment Method Code" := Customer."Payment Method Code";
    end;

    // Sin referencia, el primer cobro lleva el nº de pedido y los siguientes, nº de pedido-2, -3…
    local procedure SiguienteNoDocumento(SalesOrderNo: Code[20]) DocumentNo: Code[20]
    var
        Contador: Integer;
    begin
        DocumentNo := SalesOrderNo;
        Contador := 1;
        while EsCobroDelPedido(SalesOrderNo, DocumentNo) do begin
            Contador += 1;
            DocumentNo := CopyStr(StrSubstNo('%1-%2', SalesOrderNo, Contador), 1, MaxStrLen(DocumentNo));
        end;
    end;

    local procedure GetBillingCustomerNo(PrepagoPedido: Record "Hagen Prepago Pedido"; SellToCustomerNo: Code[20]): Code[20]
    begin
        if PrepagoPedido."Invoice to Other Customer" and (PrepagoPedido."Invoice Customer No." <> '') then
            exit(PrepagoPedido."Invoice Customer No.");
        exit(SellToCustomerNo);
    end;
}
