/**
 * Renderer Markdown ringan & zero-dependency untuk modul PL/pgSQL & Optimasi PostgreSQL.
 * Mendukung heading, code fence (dengan SQL syntax highlight), tabel GFM, callout, list, & inline formatting.
 */
(function (global) {
  function escapeHtml(str) {
    return str
      .replace(/&/g, "&amp;")
      .replace(/</g, "&lt;")
      .replace(/>/g, "&gt;")
      .replace(/"/g, "&quot;");
  }

  function highlightSQL(raw) {
    // Tokenisasi aman agar komentar & string tidak ikut di-replace keyword-nya
    const tokenRegex = /(--[^\n]*|\/\*[\s\S]*?\*\/|'[^']*(?:''[^']*)*'|\b\d+(?:\.\d+)?\b|\b[A-Za-z_][A-Za-z0-9_]*\b)/g;
    const keywords = new Set([
      "SELECT", "FROM", "WHERE", "JOIN", "LEFT", "RIGHT", "INNER", "ON", "AND", "OR", "NOT",
      "IN", "IS", "NULL", "TRUE", "FALSE", "AS", "GROUP", "BY", "HAVING", "ORDER", "ASC", "DESC",
      "LIMIT", "OFFSET", "DISTINCT", "EXISTS", "CASE", "WHEN", "THEN", "ELSE", "END", "WITH",
      "INSERT", "INTO", "VALUES", "UPDATE", "SET", "DELETE", "USING", "RETURNING", "ON", "CONFLICT",
      "DO", "DECLARE", "BEGIN", "EXCEPTION", "RAISE", "NOTICE", "IF", "ELSIF", "LOOP", "WHILE",
      "FOR", "FOREACH", "ARRAY", "EXIT", "CONTINUE", "PERFORM", "EXECUTE", "STRICT", "FOUND",
      "GET", "DIAGNOSTICS", "STACKED", "ROW_COUNT", "RETURN", "RETURNS", "QUERY", "NEXT",
      "CREATE", "OR", "REPLACE", "PROCEDURE", "FUNCTION", "TRIGGER", "BEFORE", "AFTER", "EACH",
      "ROW", "STATEMENT", "REFERENCING", "OLD", "NEW", "TABLE", "TYPE", "SCHEMA", "EXTENSION",
      "INDEX", "UNIQUE", "PRIMARY", "KEY", "REFERENCES", "CHECK", "CONSTRAINT", "INCLUDE",
      "EXPLAIN", "ANALYZE", "BUFFERS", "TIMING", "VACUUM", "STATISTICS", "PARTITION", "RANGE",
      "LANGUAGE", "PLPGSQL", "IMMUTABLE", "STABLE", "VOLATILE", "SECURITY", "DEFINER", "CALL",
      "COMMIT", "ROLLBACK", "CURSOR", "OPEN", "FETCH", "CLOSE", "ILIKE", "LIKE", "BETWEEN",
      "ALTER", "DROP", "CASCADE", "TRUNCATE", "OWNER", "TO", "REVOKE", "ALL", "PUBLIC", "DEFAULT",
      "OUT", "INOUT", "ERRCODE", "MESSAGE", "SQLSTATE", "SQLERRM", "TG_OP", "COUNT", "SUM",
      "COALESCE", "NULLIF", "ROUND", "EXTRACT", "DATE", "INTERVAL", "NOW", "CURRENT_DATE",
      "CURRENT_USER", "SESSION_USER", "FORMAT", "LOWER", "UPPER"
    ]);

    let out = "";
    let lastIndex = 0;
    let match;
    while ((match = tokenRegex.exec(raw)) !== null) {
      if (match.index > lastIndex) {
        out += escapeHtml(raw.slice(lastIndex, match.index));
      }
      const tok = match[0];
      if (tok.startsWith("--") || tok.startsWith("/*")) {
        out += `<span class="tok-cmt">${escapeHtml(tok)}</span>`;
      } else if (tok.startsWith("'")) {
        out += `<span class="tok-str">${escapeHtml(tok)}</span>`;
      } else if (/^\d/.test(tok)) {
        out += `<span class="tok-num">${escapeHtml(tok)}</span>`;
      } else if (keywords.has(tok.toUpperCase())) {
        out += `<span class="tok-kw">${escapeHtml(tok)}</span>`;
      } else {
        out += escapeHtml(tok);
      }
      lastIndex = tokenRegex.lastIndex;
    }
    if (lastIndex < raw.length) {
      out += escapeHtml(raw.slice(lastIndex));
    }
    return out;
  }

  function formatInline(text) {
    // Lindungi inline code dulu
    const codeSpans = [];
    let s = text.replace(/`([^`]+)`/g, (_, code) => {
      const idx = codeSpans.length;
      codeSpans.push(`<code>${escapeHtml(code)}</code>`);
      return `\u0000CODE${idx}\u0000`;
    });

    s = escapeHtml(s);
    // Links [text](url)
    s = s.replace(/\[([^\]]+)\]\(([^)]+)\)/g, '<a href="$2" target="_blank" rel="noopener">$1</a>');
    // Bold **text**
    s = s.replace(/\*\*([^*]+)\*\*/g, "<strong>$1</strong>");
    // Italic *text*
    s = s.replace(/(^|[^*])\*([^*]+)\*(?!\*)/g, "$1<em>$2</em>");

    // Pulihkan inline code
    s = s.replace(/\u0000CODE(\d+)\u0000/g, (_, i) => codeSpans[Number(i)]);
    return s;
  }

  function slugify(text) {
    return text
      .toLowerCase()
      .replace(/<[^>]+>/g, "")
      .replace(/[^a-z0-9\s-]/g, "")
      .trim()
      .replace(/\s+/g, "-");
  }

  function parseTableRow(line) {
    const trimmed = line.trim().replace(/^\|/, "").replace(/\|$/, "");
    return trimmed.split("|").map((c) => c.trim());
  }

  function isTableSeparator(line) {
    return /^\s*\|?\s*:?-{2,}:?\s*(\|\s*:?-{2,}:?\s*)+\|?\s*$/.test(line);
  }

  function renderMarkdown(md) {
    const lines = md.replace(/\r\n/g, "\n").split("\n");
    const html = [];
    const headings = [];
    let i = 0;

    while (i < lines.length) {
      const line = lines[i];

      // 1. Fenced code block
      const fenceMatch = line.match(/^```(\w*)/);
      if (fenceMatch) {
        const lang = (fenceMatch[1] || "text").toLowerCase();
        const codeLines = [];
        i++;
        while (i < lines.length && !/^```\s*$/.test(lines[i])) {
          codeLines.push(lines[i]);
          i++;
        }
        i++; // skip closing ```
        const rawCode = codeLines.join("\n");
        const renderedCode = lang === "sql" ? highlightSQL(rawCode) : escapeHtml(rawCode);
        html.push(
          `<div class="code-block-wrap">` +
            `<div class="code-block-header"><span>${escapeHtml(lang.toUpperCase())}</span>` +
            `<button type="button" class="copy-btn">Salin</button></div>` +
            `<pre><code>${renderedCode}</code></pre>` +
          `</div>`
        );
        continue;
      }

      // 2. Horizontal rule
      if (/^\s*---+\s*$/.test(line)) {
        html.push("<hr />");
        i++;
        continue;
      }

      // 3. Heading
      const hMatch = line.match(/^(#{1,4})\s+(.+)$/);
      if (hMatch) {
        const level = hMatch[1].length;
        const rawTitle = hMatch[2].trim();
        const id = slugify(rawTitle) || `sec-${i}`;
        if (level === 2 || level === 3) {
          headings.push({ level, id, text: rawTitle.replace(/`/g, "") });
        }
        html.push(`<h${level} id="${id}">${formatInline(rawTitle)}</h${level}>`);
        i++;
        continue;
      }

      // 4. Table
      if (line.includes("|") && i + 1 < lines.length && isTableSeparator(lines[i + 1])) {
        const headers = parseTableRow(line);
        i += 2; // skip header + separator
        const rows = [];
        while (i < lines.length && lines[i].includes("|") && lines[i].trim() !== "") {
          rows.push(parseTableRow(lines[i]));
          i++;
        }
        let t = `<div class="table-scroll"><table><thead><tr>`;
        headers.forEach((h) => (t += `<th>${formatInline(h)}</th>`));
        t += `</tr></thead><tbody>`;
        rows.forEach((r) => {
          t += `<tr>`;
          headers.forEach((_, idx) => {
            t += `<td>${formatInline(r[idx] || "")}</td>`;
          });
          t += `</tr>`;
        });
        t += `</tbody></table></div>`;
        html.push(t);
        continue;
      }

      // 5. Blockquote / Callout
      if (/^\s*>\s?/.test(line)) {
        const quoteLines = [];
        while (i < lines.length && /^\s*>\s?/.test(lines[i])) {
          quoteLines.push(lines[i].replace(/^\s*>\s?/, ""));
          i++;
        }
        const joined = quoteLines.join("\n");
        let cls = "";
        if (/\*\*WARNING/i.test(joined) || /\*\*Peringatan/i.test(joined)) cls = "callout-warning";
        else if (/\*\*UAS FOCUS/i.test(joined)) cls = "callout-uas";
        else if (/\*\*TIP/i.test(joined) || /\*\*PENTING/i.test(joined)) cls = "callout-tip";

        // Render inner blocks cleanly (supports inner code fences/lists inside blockquote)
        const inner = renderMarkdown(joined);
        html.push(`<blockquote class="${cls}">${inner.html}</blockquote>`);
        continue;
      }

      // 6. Unordered or Ordered List (termasuk nested sederhana)
      if (/^\s*([-*]|\d+\.)\s+/.test(line)) {
        const isOrdered = /^\s*\d+\.\s+/.test(line);
        const tag = isOrdered ? "ol" : "ul";
        const items = [];
        while (
          i < lines.length &&
          (/^\s*([-*]|\d+\.)\s+/.test(lines[i]) ||
            (/^\s{2,}\S/.test(lines[i]) && items.length > 0))
        ) {
          if (/^\s*([-*]|\d+\.)\s+/.test(lines[i])) {
            items.push(lines[i].replace(/^\s*([-*]|\d+\.)\s+/, ""));
          } else {
            items[items.length - 1] += "\n" + lines[i].replace(/^\s{2,4}/, "");
          }
          i++;
        }
        let listHtml = `<${tag}>`;
        items.forEach((item) => {
          // Jika ada sub-list atau code block di dalam item
          if (item.includes("\n")) {
            const sub = renderMarkdown(item);
            listHtml += `<li>${sub.html}</li>`;
          } else {
            listHtml += `<li>${formatInline(item)}</li>`;
          }
        });
        listHtml += `</${tag}>`;
        html.push(listHtml);
        continue;
      }

      // 7. Blank line
      if (line.trim() === "") {
        i++;
        continue;
      }

      // 8. Paragraph
      const pLines = [];
      while (
        i < lines.length &&
        lines[i].trim() !== "" &&
        !/^(#{1,4}|```|>\s?|\s*---+\s*$|\s*([-*]|\d+\.)\s+)/.test(lines[i]) &&
        !(lines[i].includes("|") && i + 1 < lines.length && isTableSeparator(lines[i + 1]))
      ) {
        pLines.push(lines[i]);
        i++;
      }
      if (pLines.length > 0) {
        html.push(`<p>${formatInline(pLines.join(" "))}</p>`);
      }
    }

    return { html: html.join("\n"), headings };
  }

  global.MarkdownLite = { render: renderMarkdown };
})(window);
