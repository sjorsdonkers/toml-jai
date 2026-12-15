string_to_type :: (contents: string, $Target: Type, $caller: Scope = #scope_caller) -> ok:=false, value:Target {
    auto_release_temp_maybe();

    ok, value := string_to_value_shared_memory(contents,, temp);
    if !ok { empty: Target; return false, empty; }
    ok=, target := value_to_type(value, Target, caller);
    return ok, target;
}

value_to_type :: (toml: Value, $Target: Type, $caller: Scope = #scope_caller) -> ok:=false, value:Target {
    auto_release_temp_maybe();

    cfg := context.toml;
    cfg.value_to_type = #run,stallable generate_value_to_type(Target, caller);
    info :: type_info(Target);
    root_name := ifx info.type == .STRUCT then info.(*Type_Info_Struct).name else "root";
    target: Target;
    ok := cfg.value_to_type(toml, Any.{info, *target}, root_name, "",, toml=cfg);
    return ok, target;
}

// Custom handlers can delegate here with a default-initialized destination.
default_value_to_type :: (toml: Value, output: Any, name:string, parent_name:string) -> ok:=false {
    slot := output.value_pointer; assert(slot != null);
    info := output.type;

    if #complete info.type == {
    case .INTEGER;
        expect(toml.kind, .INT, parent_name, name);
        valid, low, high := range_check_and_store(toml.int_value, xx info, slot);
        if !valid { return_with_error("Value for %.% is out of range. Given % expected min % max %", parent_name, name, toml.int_value, low, high); }
    case .FLOAT;
        if toml.kind != .INT expect(toml.kind, .FLOAT, parent_name, name); // Allow int to float conversion
        if      info.runtime_size == 4 { cast(*float32, slot).* = ifx toml.kind == .INT then cast(float32, toml.int_value) else cast(float32, toml.float_value); }
        else if info.runtime_size == 8 { cast(*float64, slot).* = ifx toml.kind == .INT then cast(float64, toml.int_value) else               toml.float_value;  }
        else { return_with_error("Unsupported float size %", info.runtime_size); }
    case .BOOL;
        expect(toml.kind, .BOOL, parent_name, name);
        cast(*bool, slot).* = toml.bool_value;
    case .STRING;
        expect(toml.kind, .STRING, parent_name, name);
        cast(*string, slot).* = copy_string(toml.string_value);
    case .POINTER;
        if toml == context.toml.null_value return true; // Null pointer
        pointer_info :*Type_Info_Pointer= xx info;
        memory := alloc(pointer_info.pointer_to.runtime_size);
        initialize_memory(memory, pointer_info.pointer_to);
        cast(**void, slot).* = memory;
        return context.toml.value_to_type(toml, Any.{pointer_info.pointer_to, memory}, name, parent_name);
    case .VOID;
        expect(toml.kind, .TABLE, parent_name, name);
        if toml.table.count != 0 { return_with_error("Expected empty table for %.%, got %", parent_name, name, toml.table.count);  }
    case .STRUCT;
        expect(toml.kind, .TABLE, parent_name, name);
        struct_info := context.toml.modify_type_info(info.(*Type_Info_Struct),, temp);
        if struct_info.textual_flags & .UNION return value_to_union(toml.table, slot, struct_info, name, parent_name);
        for member: struct_info.members {
            if member.flags & (.CONSTANT |.IMPORTED) continue;
            found, value_ptr := table_find_value_by_key(*toml, member.name);
            if found {
                ok:= context.toml.value_to_type(value_ptr.*, Any.{member.type, slot + member.offset_in_bytes}, member.name, name);  if !ok return;
            } else if !(member.flags & .OVERLAY) && !array_find(member.notes, "serialize:default") {
                return_with_error("Missing field %.%", struct_info.name, ifx member.name then member.name else "anonymous");
            }
        }
    case .ARRAY;
        expect(toml.kind, .ARRAY, parent_name, name);
        array_info :*Type_Info_Array= xx info;
        element_type := array_info.element_type;
        fill_array :: (toml_array: []Value, slot: *void, item_info: *Type_Info, parent_name:string) -> ok:=false {
            for idx: 0..toml_array.count-1 {
                item_slot := slot + item_info.runtime_size * idx;
                ok := context.toml.value_to_type(toml_array[idx], Any.{item_info, item_slot}, "[item]", parent_name); if !ok return;
            }
            return true;
        }
        if #complete array_info.array_type == {
        case .FIXED;
            if toml.array.count != array_info.array_count { return_with_error("Fixed array %.% expected % items, got %", parent_name, name, array_info.array_count, toml.array.count); }
            ok := fill_array(toml.array, slot, element_type, name); if !ok return; // NOTE .FIXED is inside the struct so already initialized
        case .VIEW;
            array := cast(*[] u8, slot);
            array.data = alloc(toml.array.count * element_type.runtime_size);
            array.count = toml.array.count;
            initialize_memory(array.data, element_type, array.count);
            ok := fill_array(toml.array, array.data, element_type, name); if !ok return;
        case .RESIZABLE;
            array := cast(*[..] u8, slot);
            array_reserve(array, toml.array.count * element_type.runtime_size);
            array.count = toml.array.count;
            initialize_memory(array.data, element_type, array.count);
            ok := fill_array(toml.array, array.data, element_type, name); if !ok return;
        }
    case .ANY;
        if toml == context.toml.null_value return true; // Similar to null pointer
        any_value :*Any_Struct= xx slot;
        any_value.type = type_info(Value);
        any_value.value_pointer = alloc(any_value.type.runtime_size);
        any_value.value_pointer.(*Value).* = copy(toml);
    case .ENUM;
        expect(toml.kind, .STRING, parent_name, name);
        enum_info :*Type_Info_Enum= xx info;
        found, index := array_find(enum_info.names, toml.string_value);
        if !found { return_with_error("String % is not a variant of enum %", toml.string_value, enum_info.name); }
        Reflection.set_enum_value(slot, enum_info, enum_info.values[index]);
    case .VARIANT;
        variant_info := info.(*Type_Info_Variant);
        if variant_info.variant_flags & .DISTINCT {
            return default_value_to_type(toml, Any.{variant_base(info), slot}, name, parent_name);
        }
        return context.toml.value_to_type(toml, Any.{variant_info.variant_of, slot}, name, parent_name);
    case .PROCEDURE; #through; case .OVERLOAD_SET; #through; case .POLYMORPHIC_VARIABLE; #through;
    case .TYPE;      #through; case .CODE;         #through; case .UNTYPED_LITERAL;      #through;
    case .UNTYPED_ENUM; #through; case .SCOPE; return_with_error("Deserialization to type % is not supported", info.type);
    }
    return true;
}

#scope_module
value_to_union :: (table: []KeyValue, slot: *void, info: *Type_Info_Struct, name:string, parent:string) -> ok:=false {
    if !(info.textual_flags & .UNION_IS_TAGGED) return_with_error("Untagged union % requires a handler", info.name);
    if table.count == 0 && array_find(info.notes, "serialize:default") return true;
    if table.count != 1 return_with_error("Tagged union %.% requires exactly one key-value pair", parent, name);
    entry := table[0];
    if !entry.key return_with_error("Tagged union %.% requires a non-empty key", parent, name);

    tag := info.members[0];
    tag_slot := slot + tag.offset_in_bytes;
    assert(tag.type.runtime_size <= size_of(u64));
    for binding: info.tagged_union_bindings {
        member := info.members[binding.member_index];
        if member.name != entry.key continue;

        // Initialize shared storage only when switching members. Keep the union's own defaults otherwise.
        member_slot := slot + member.offset_in_bytes;
        if memcmp(tag_slot, *binding.constant_value, tag.type.runtime_size) != 0 {
            memcpy(tag_slot, *binding.constant_value, tag.type.runtime_size);
            initialize_memory(member_slot, member.type);
        }
        return context.toml.value_to_type(entry.value, Any.{member.type, member_slot}, entry.key, name);
    }
    return_with_error("No member bound to key % in union %.%", entry.key, parent, name);
}

#scope_export
expect :: inline (given: Value.Kind, expected: Value.Kind, struct_name: string, member_name: string) #expand {
    if given != expected { log_error("Wrong type for %.%, expected %, got % ", struct_name, member_name, expected, given); return,invoker; }
}

#scope_module

//
// Generic memory utilities
//

initialize_memory :: (memory: *void, info: *Type_Info, count:s64=1) {
    if count <= 0 || info.runtime_size <= 0 return;
    total_size := count * info.runtime_size;

    if info.type == {
    case .STRUCT;
        struct_info :*Type_Info_Struct= xx info;
        if struct_info.initializer {
            current := memory;
            for 0..count-1 {
                struct_info.initializer(current);
                current += struct_info.runtime_size;
            }
            return;
        }
    case .ARRAY;
        array_info :*Type_Info_Array= xx info;
        if array_info.array_type == .FIXED {
            initialize_memory(memory, array_info.element_type, array_info.array_count);
            return;
        }
    case .VARIANT;
        variant_info :*Type_Info_Variant= xx info;
        initialize_memory(memory, variant_info.variant_of);
        return;
    }
    memset(memory, 0, total_size);
}

get_integer_value :: (data: *void, info: *Type_Info_Integer) -> ok:=false, value:s64=0 {
    if info.runtime_size == {
        case 1; return true, ifx info.signed then data.(*s8) .*.(s64) else data.(*u8) .*.(s64);
        case 2; return true, ifx info.signed then data.(*s16).*.(s64) else data.(*u16).*.(s64);
        case 4; return true, ifx info.signed then data.(*s32).*.(s64) else data.(*u32).*.(s64);
        case 8; return true, ifx info.signed then data.(*s64).*.(s64) else {
            output := data.(*u64).*;
            if output > 0x7fff_ffff_ffff_ffff { return_with_error("Value % is out of s64 range", output); }
            output.(s64, no_check);
        };
        case; assert(false); return;
    }
}

range_check_and_store :: (value: s64, info: *Type_Info_Integer, pointer: *void) -> ok:bool, low:s64, high:s64 {
    low, high :s64= ---;
    if info.signed || info.runtime_size == 8 {
        low, high =    Reflection.signed_integer_range_from_size(info.runtime_size);
    } else {
        ulow, uhigh := Reflection.unsigned_integer_range_from_size(info.runtime_size);
        low, high = ulow.(s64), uhigh.(s64);
    }
    if (value < low) || (value > high)  return false, low, high;

    if info.signed if info.runtime_size == {
        case 1; pointer.(*s8) .* = xx,no_check value;
        case 2; pointer.(*s16).* = xx,no_check value;
        case 4; pointer.(*s32).* = xx,no_check value;
        case 8; pointer.(*s64).* = xx,no_check value;
    }
    else if info.runtime_size == {
        case 1; pointer.(*u8) .* = xx,no_check value;
        case 2; pointer.(*u16).* = xx,no_check value;
        case 4; pointer.(*u32).* = xx,no_check value;
        case 8; pointer.(*u64).* = xx,no_check value;
    }
    return true, low, high;
}

auto_release_temp_maybe :: (loc := #caller_location, caller_scope := #scope_caller) #expand {
    is_temp := context.allocator.proc == temporary_allocator_proc;
    __mark := get_temporary_storage_mark();
    defer,scope(caller_scope) if !is_temp set_temporary_storage_mark(__mark, loc);

    // Drop references to temporary storage before rewinding it, even on an early return.
    defer,scope(caller_scope) context.toml.type_info_cache = .{};
    defer,scope(caller_scope) context.toml.index_maps = [..]Table(string, s64).{};
}
