"""Strict ELF64 LE x86 parser with separate ET_REL section-offset coordinates."""
from dataclasses import dataclass
import hashlib
import struct


class ProofError(ValueError):
    pass


def need(condition, message):
    if not condition:
        raise ProofError(message)


def digest(payload):
    return hashlib.sha256(payload).hexdigest()


@dataclass(frozen=True)
class Section:
    index: int
    name: str
    kind: int
    flags: int
    address: int
    offset: int
    size: int
    link: int = 0
    info: int = 0
    alignment: int = 1
    entry_size: int = 0


@dataclass(frozen=True)
class Symbol:
    table: int
    index: int
    name: str
    info: int
    other: int
    section: int
    value: int
    size: int

    @property
    def kind(self):
        return self.info & 15

    @property
    def binding(self):
        return self.info >> 4


@dataclass(frozen=True)
class Relocation:
    section: int
    target_section: int
    symbol_table: int
    index: int
    offset: int
    kind: int
    symbol_index: int
    addend: int


class ELF:
    def __init__(self, payload):
        self.payload = payload
        self.sha256 = digest(payload)
        need(len(payload) >= 64 and payload[:7] == b"\x7fELF\x02\x01\x01", "ELF64 LE version1 header required")
        header = struct.unpack_from("<16sHHIQQQIHHHHHH", payload)
        self.kind, machine = header[1:3]
        need(self.kind in (1, 2, 3) and machine == 62 and header[3] == 1, "x86_64 REL/EXEC/DYN required")
        shoff, ehsize, shentsize, shnum, shstr = header[6], header[8], header[11], header[12], header[13]
        need(ehsize == 64 and shentsize == 64 and shnum > 0 and shstr < shnum, "extended/invalid section table unsupported")
        need(shoff + shnum * 64 <= len(payload), "section header table outside file")
        self.header = {"kind": self.kind, "machine": machine, "section_count": shnum, "section_header_offset": shoff}
        raw = [struct.unpack_from("<IIQQQQIIQQ", payload, shoff + i * 64) for i in range(shnum)]
        names = raw[shstr]
        need(names[1] == 3 and names[4] + names[5] <= len(payload), "invalid section name string table")
        strings = payload[names[4]:names[4] + names[5]]
        self.sections = {}
        for i, row in enumerate(raw):
            name = self.string(strings, row[0])
            section = Section(i, name, row[1], row[2], row[3], row[4], row[5], row[6], row[7], row[8], row[9])
            need(section.kind == 8 or section.offset + section.size <= len(payload), "section outside file: " + name)
            need(section.alignment == 0 or section.alignment & (section.alignment - 1) == 0, "invalid section alignment")
            self.sections[i] = section
        self.symbol_tables, self.symbols, self.relocations = {}, [], []
        for section in self.sections.values():
            if section.kind not in (2, 11):
                continue
            need(section.entry_size == 24 and section.size % 24 == 0, "invalid symbol table entry width")
            strings_section = self.sections.get(section.link)
            need(strings_section is not None and strings_section.kind == 3, "invalid symbol string table link")
            names = self.section_bytes(strings_section.index)
            symbols = []
            for i in range(section.size // 24):
                name, info, other, shndx, value, size = struct.unpack_from("<IBBHQQ", payload, section.offset + i * 24)
                symbol = Symbol(section.index, i, self.string(names, name), info, other, shndx, value, size)
                symbols.append(symbol)
            self.symbol_tables[section.index] = symbols
            self.symbols.extend(symbols)
        for section in self.sections.values():
            if section.kind != 4:
                continue
            need(section.entry_size == 24 and section.size % 24 == 0 and section.link in self.symbol_tables,
                 "invalid RELA entry width/symbol table")
            need(section.info in self.sections, "invalid RELA target section")
            for i in range(section.size // 24):
                offset, info, addend = struct.unpack_from("<QQq", payload, section.offset + i * 24)
                symbol_index, kind = info >> 32, info & 0xFFFFFFFF
                need(symbol_index < len(self.symbol_tables[section.link]), "RELA symbol index outside table")
                self.relocations.append(Relocation(section.index, section.info, section.link, i, offset, kind, symbol_index, addend))

    @staticmethod
    def string(payload, offset):
        need(0 <= offset < len(payload), "string offset outside table")
        end = payload.find(b"\0", offset)
        need(end >= 0, "unterminated ELF string")
        return payload[offset:end].decode("utf-8")

    def section_named(self, name):
        choices = [section for section in self.sections.values() if section.name == name]
        need(len(choices) == 1, "section name is missing or ambiguous: " + name)
        return choices[0]

    def section_bytes(self, index):
        section = self.sections[index]
        need(section.kind != 8, "NOBITS has no file-backed bytes")
        return self.payload[section.offset:section.offset + section.size]

    def section_slice(self, index, offset, size):
        section = self.sections[index]
        need(0 <= offset and 0 <= size and offset + size <= section.size, "section-offset extent outside section")
        return self.section_bytes(index)[offset:offset + size]

    def virtual_slice(self, address, size, readonly=False, executable=False):
        need(self.kind != 1, "ET_REL has no common virtual address space; use section offsets")
        choices = [section for section in self.sections.values() if section.flags & 2 and section.kind != 8
                   and section.address <= address and address + size <= section.address + section.size]
        need(len(choices) == 1, "virtual extent is missing, overlapping, or outside one section")
        section = choices[0]
        need(not readonly or not section.flags & (1 | 4), "data extent is writable or executable")
        need(not executable or section.flags & 4, "code extent is not executable")
        return self.section_slice(section.index, address - section.address, size)

    def symbol_for(self, relocation):
        return self.symbol_tables[relocation.symbol_table][relocation.symbol_index]

    def defined_functions(self):
        return [symbol for symbol in self.symbols if symbol.kind == 2 and symbol.section in self.sections
                and self.sections[symbol.section].flags & 4 and symbol.size > 0]
