type_to_string :: (input: $Input, $Extra_Types: []Type = Type.[], $caller: Scope = #scope_caller) -> ok:=false, toml:string="" {
    builder: String_Builder;
    ok := type_to_builder(*builder, input, Extra_Types, caller); if !ok return;
    return true, builder_to_string(*builder);
}

type_to_builder :: (builder: *String_Builder, input: $Input, $Extra_Types: []Type = Type.[], $caller: Scope = #scope_caller) -> ok:=false {
    cfg := context.toml;
    cfg.type_to_value = #run,stallable generate_type_to_value(Input, Extra_Types, caller);
    return write_to_builder(builder, input,, toml=cfg);
}

type_to_value :: (input: $Input, $Extra_Types: []Type = Type.[], $caller: Scope = #scope_caller) -> ok:=false, value:Value=.{} {
    cfg := context.toml;
    cfg.type_to_value = #run,stallable generate_type_to_value(Input, Extra_Types, caller);
    ok, value := write_to_value(input,, toml=cfg);
    return ok, value;
}

#scope_file
write_to_builder :: (builder: *String_Builder, input: Any) -> ok:=false {
    auto_release_temp_maybe();

    if !input.value_pointer return_with_error("Cannot write an empty Any as a TOML document");
    ok, value := context.toml.type_to_value(input,, temp); if !ok return;
    if value.kind != .TABLE return_with_error("Expected a table at the root of a TOML document, got %", value.kind);
    if !(builder.flags & .INITIALIZED) init_string_builder(builder);
    table_to_builder(builder, value,, temp);
    return true;
}

write_to_value :: (input: Any) -> ok:=false, value:Value=.{} {
    auto_release_temp_maybe();

    ok, value := context.toml.type_to_value(input,, temp); if !ok return;
    return true, copy(value);
}

#scope_export
// Custom handlers can delegate here. The result may borrow storage from the input.
default_type_to_value :: (input: Any) -> ok:=false, toml:Value=.{} {
    slot := input.value_pointer; if !slot return true, context.toml.null_value;
    info := input.type;

    if #complete info.type == {
    case .INTEGER;
        ok, value := get_integer_value(slot, xx info); if !ok return;
        return true, .{kind=.INT, int_value=value};
    case .FLOAT;
        if      info.runtime_size == 4 { return true, .{kind=.FLOAT, float_value=cast(*float32, slot).*}; }
        else if info.runtime_size == 8 { return true, .{kind=.FLOAT, float_value=cast(*float64, slot).*}; }
        else { assert(false, "Unsupported float size %", info.runtime_size); }
    case .BOOL;   return true, .{kind=.BOOL, bool_value=cast(*bool, slot).*};
    case .STRING; return true, .{kind=.STRING, string_value=cast(*string, slot).*}; // No deep copy!
    case .POINTER;
        if cast(**void, slot).* == null return true, context.toml.null_value; // User can change default null value as module parameter
        ok, value := context.toml.type_to_value(Any.{cast(*Type_Info_Pointer, info).pointer_to, cast(**void, slot).*});
        return ok, value;
    case .VOID;  return true, .{};
    case .STRUCT;
        struct_info := context.toml.modify_type_info(info.(*Type_Info_Struct));
        if struct_info.textual_flags & .UNION {
            ok, value := union_to_value(slot, struct_info);
            return ok, value;
        }
        table: [..]KeyValue;
        for member: struct_info.members {
            if member.flags & (.CONSTANT | .IMPORTED | .OVERLAY) continue; // We don't print overlay members, just the primary variables they overlay
            ok, member_value:= context.toml.type_to_value(Any.{member.type, slot + member.offset_in_bytes});  if !ok return;
            array_add(*table, KeyValue.{key=member.name, value=member_value});
        }
        return true, .{kind=.TABLE, table=table};
    case .ARRAY;
        array_info :*Type_Info_Array= xx info;
        array_count:= ifx array_info.array_type == .FIXED then array_info.array_count else cast(*s64,   slot).*;
        array_slot := ifx array_info.array_type == .FIXED then slot                   else cast(**void, slot+8).*;

        array: [..]Value;
        array_reserve(*array, array_count);
        for idx: 0..array_count-1 {
            element_slot:= array_slot + array_info.element_type.runtime_size * idx;
            ok, record_value:= context.toml.type_to_value(Any.{array_info.element_type, element_slot}); if !ok return;
            array_add(*array, record_value);
        }
        return true, .{kind=.ARRAY, array=array};
    case .ANY;
        any_value :*Any_Struct= xx slot;
        ok, value:= context.toml.type_to_value(Any.{any_value.type, any_value.value_pointer});
        return ok, value;
    case .ENUM;
        enum_info :*Type_Info_Enum= xx info;
        enum_value:= Reflection.get_enum_value(slot, enum_info);
        for enum_info.values  if it == enum_value {
            return true, .{kind=.STRING, string_value=enum_info.names[it_index]};
        }
        return_with_error("Enum value % not found in enum %", enum_value, enum_info.name);
    case .VARIANT;
        variant_info := info.(*Type_Info_Variant);
        if variant_info.variant_flags & .DISTINCT {
            ok, value := default_type_to_value(Any.{variant_base(info), slot});
            return ok, value;
        }
        ok, value := context.toml.type_to_value(Any.{variant_info.variant_of, slot});
        return ok, value;
    case .PROCEDURE; #through;  case .OVERLOAD_SET; #through;  case .POLYMORPHIC_VARIABLE; #through;
    case .TYPE;      #through;  case .CODE;         #through;  case .UNTYPED_LITERAL;      #through;
    case .UNTYPED_ENUM; #through; case .SCOPE;
    }
    return_with_error("Parsing of type % is not supported", info.type);
}

#scope_file
union_to_value :: (slot: *void, info: *Type_Info_Struct) -> ok:=false, value:Value=.{} {
    if !(info.textual_flags & .UNION_IS_TAGGED) return_with_error("Untagged union % requires a handler", info.name);

    // Jai stores the low bytes of the tag in a u64 without sign extension.
    tag := info.members[0];
    tag_value: u64;
    assert(tag.type.runtime_size <= size_of(u64));
    memcpy(*tag_value, slot + tag.offset_in_bytes, tag.type.runtime_size);

    for binding: info.tagged_union_bindings {
        if binding.constant_value != tag_value continue;
        member := info.members[binding.member_index];
        if !member.name return_with_error("Active member of union % must have a name", info.name);

        ok, value := context.toml.type_to_value(Any.{member.type, slot + member.offset_in_bytes}); if !ok return;
        table: [..]KeyValue;
        array_add(*table, KeyValue.{key=member.name, value=value});
        return true, .{kind=.TABLE, table=table};
    }
    return_with_error("No member bound to tag % in union %", tag_value, info.name);
}

#scope_export
////////////////////////////////////////////////////////////////////////////////////////
// NOTE: Print procedures after this use context.print_style for int/float formatting //
////////////////////////////////////////////////////////////////////////////////////////

table_to_builder :: (builder: *String_Builder, value: Value, parent_key:="", $root:=true) {
    assert(value.kind == .TABLE, "Only tables can be serialized at the top level, got %", value.kind);
    #if root {
        old_style := context.print_style;
        context.print_style = .{default_format_float=context.toml.default_format_float, default_format_int=context.toml.default_format_int};
        defer context.print_style = old_style;
    }

    // Key=Value pairs
    for value.table  if !is_table_header(it.value) && !is_array_of_tables(it.value) {
        keyvalue_to_builder(builder, it);
        append(builder, "\n");
    }
    // [Table.Header]
    for value.table  if is_table_header(it.value) {
        dotted_key := build_dotted_key(parent_key, it.key);
        next_is_header := true; // Do not start a [table.header] yet if the next table is also a table header
        for it.table if !is_table_header(it.value) { next_is_header = false; break; }
        if !next_is_header {
            append(builder, "[");
            append(builder, dotted_key);
            append(builder, "]\n");
        }
        table_to_builder(builder, it.value, dotted_key, false);
    }
    // [[Array.Of.Tables.Header]]
    for value.table  if is_array_of_tables(it.value) {
        dotted_key := build_dotted_key(parent_key, it.key);
        for it.array {
            append(builder, "[[");
            append(builder, dotted_key);
            append(builder, "]]\n");
            table_to_builder(builder, it, dotted_key, false);
        }
    }
}

keyvalue_to_builder :: (builder: *String_Builder, key_value: KeyValue) {
    // Recursively print a dotted key
    escaped_to_builder(builder, key_value.key, true);
    if key_value.kind == .TABLE && key_value.table.count == 1 {
        append(builder, ".");
        keyvalue_to_builder(builder, key_value.table[0]);
        return;
    } // If this is a table with multiple values we print it as an inline table.

    // We print the value inside this procedure as only the very last value needs to be printed
    append(builder, "=");
    inline_value_to_builder(builder, key_value.value);
}

inline_value_to_builder :: (builder: *String_Builder, value: Value) {
    if #complete value.kind == {
    case .BOOL; print_item_to_builder(builder, value.bool_value);
    case .INT;  print_item_to_builder(builder, value.int_value);
    case .FLOAT;
        if naninf_to_builder_maybe(builder, value.float_value, *context.print_style.default_format_float) return;
        print_item_to_builder(builder, value.float_value);
    case .STRING;   escaped_to_builder(builder, value.string_value, false);
    case .DATETIME; print_datetime_to_builder(builder, value.datetime);
    case .ARRAY;
        append(builder, "[");
        for value.array {
            inline_value_to_builder(builder, it);
            if it_index + 1 != value.array.count then append(builder, ", ");
        }
        append(builder, "]");
    case .TABLE;
        append(builder, "{");
        for value.table {
            keyvalue_to_builder(builder, it);
            if it_index + 1 != value.table.count then append(builder, ", ");
        }
        append(builder, "}");
    case .FORMAT_INT;  print_integer(builder, value.format_int);
    case .FORMAT_FLOAT;
        format:= value.format_float.value;
        assert(variant_base(format.type).type == .FLOAT);
        f8: float64;
        if      format.type.runtime_size == 4 { f8 = format.value_pointer.(*float32).*; }
        else if format.type.runtime_size == 8 { f8 = format.value_pointer.(*float64).*; }
        else { assert(false, "Unsupported float size %", format.type.runtime_size); }

        if naninf_to_builder_maybe(builder, f8, value.format_float) return;
        print_float(builder, value.format_float.*);
    }
}

escaped_to_builder :: (builder: *String_Builder, str: string, $is_key: bool) {
    #if is_key { if is_bare_key(str) { append(builder, str); return; } }

    append(builder, "\""); // TODO consider single ' and multiline strings, Note multiline should impact is_inline_table
	for str if it == {
        case "\x08"; append(builder, "\\b");
        case "\t";   append(builder, "\\t");
        case "\n";   append(builder, "\\n");
        case "\x0c"; append(builder, "\\f");
        case "\r";   append(builder, "\\r");
        case "\"";   append(builder, "\\\"");
        case "\\";   append(builder, "\\\\");
        case "\x1b";
            if context.toml.version >= .V1_1_0 {
                append(builder, "\\e");
                continue;
            }
            #through;
        case;
            is_control := it <= 0x1F || it == 0x7F;
            if is_control print_to_builder(builder, "\\u%", FormatInt.{value=it, minimum_digits=4, base=16});
            else          append(builder, it);
    }
    append(builder, "\"");
}

// Remove when stb_print_float or FormatFloat support configuring the nan/inf_label
naninf_to_builder_maybe :: (builder: *String_Builder, value: float64, format: *FormatFloat) -> nan_or_inf:bool {
    is_nan, is_inf := Math.is_nan_is_inf(value);
    if !is_nan && !is_inf  return false;
    format_ := format.*;           // Copy format to avoid leaking data onto the context
    format_.value = value;
    ifnan := sprint("%", format_); // Use print to adhere to formatting like width
    to_lower_in_place(ifnan);      // Print uses Inf and NaN instead of inf and nan
    append(builder, ifnan);
    return true;
}

// true if it would otherwise introduce additional braces or brackets, so no in-line tables or arrays in in-line tables,
// additionally also not: a = {b.c = 1, b.d = 2, e = 3} as it is equivalent to: a = { b= {c = 1, d = 2}, e = 3}
is_table_header :: (value: Value) -> bool {
    is_inline_table :: (table: []KeyValue) -> bool {
        for table if it.kind == .TABLE || it.kind == .ARRAY then return false;
        return true;
    }
    is_single_value :: (table: []KeyValue) -> bool {
        if is_inline_table(table)  return true;
        if table.count != 1        return false;
        if table[0].kind == .TABLE return is_single_value(table[0].table);
        if table[0].kind == .ARRAY return false;
        return true;
    }
    if value.kind != .TABLE return false;
    return !is_single_value(value.table);
}

// true if all elements are tables of any kind
is_array_of_tables :: (value: Value) -> bool {
    if value.kind != .ARRAY return false;
    if value.array.count == 0 return false;
    for value.array if it.kind != .TABLE return false;
    return true;
}

build_dotted_key :: (parent_key: string, key: string) -> string {
    key_builder: String_Builder;
    if parent_key {
        append(*key_builder, parent_key);
        append(*key_builder, ".");
    }
    escaped_to_builder(*key_builder, key, true);
    return builder_to_string(*key_builder);
}

variant_base :: (info: *Type_Info) -> *Type_Info {
    while info.type == .VARIANT {
        info = info.(*Type_Info_Variant).variant_of;
    }
    return info;
}
