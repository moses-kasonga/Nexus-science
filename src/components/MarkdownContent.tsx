import type { ReactNode } from "react";
import "./markdown-content.css";

function renderInlineMarkdown(value: string): ReactNode[] {
  const tokenPattern = /(\x60[^\x60]+\x60|\*\*\*[^*]+?\*\*\*|\*\*[^*]+?\*\*|~~[^~]+?~~|\*[^*\n]+?\*|_[^_\n]+?_|\[[^\]]+\]\(https?:\/\/[^)\s]+\))/g;
  return value.split(tokenPattern).filter(Boolean).map((part, index) => {
    if (part.startsWith("\x60") && part.endsWith("\x60")) return <code key={index} className="moise-inline-code">{part.slice(1, -1)}</code>;
    if (part.startsWith("***") && part.endsWith("***")) return <strong key={index}><em>{renderInlineMarkdown(part.slice(3, -3))}</em></strong>;
    if (part.startsWith("**") && part.endsWith("**")) return <strong key={index}>{renderInlineMarkdown(part.slice(2, -2))}</strong>;
    if (part.startsWith("~~") && part.endsWith("~~")) return <del key={index}>{renderInlineMarkdown(part.slice(2, -2))}</del>;
    if (part.startsWith("*") && part.endsWith("*")) return <em key={index}>{renderInlineMarkdown(part.slice(1, -1))}</em>;
    if (part.startsWith("_") && part.endsWith("_")) return <em key={index}>{renderInlineMarkdown(part.slice(1, -1))}</em>;
    const link = part.match(/^\[([^\]]+)\]\((https?:\/\/[^)\s]+)\)$/);
    if (link) return <a key={index} href={link[2]} target="_blank" rel="noopener noreferrer">{link[1]}</a>;
    return part;
  });
}

export default function MarkdownContent({ content }: { content: string }) {
  const blocks: ReactNode[] = [];
  const lines = content.replace(/\r/g, "").split("\n");
  let paragraph: string[] = [];
  let listItems: string[] = [];
  let listType: "ul" | "ol" | null = null;
  let codeLines: string[] = [];
  let inCode = false;

  const flushParagraph = () => {
    if (!paragraph.length) return;
    blocks.push(<p key={blocks.length}>{paragraph.map((line, index) => <span key={index}>{index > 0 && <br />}{renderInlineMarkdown(line)}</span>)}</p>);
    paragraph = [];
  };
  const flushList = () => {
    if (!listItems.length || !listType) return;
    const items = listItems.map((item, index) => <li key={index}>{renderInlineMarkdown(item)}</li>);
    blocks.push(listType === "ol" ? <ol key={blocks.length}>{items}</ol> : <ul key={blocks.length}>{items}</ul>);
    listItems = [];
    listType = null;
  };
  const flushCode = () => {
    if (!inCode) return;
    blocks.push(<pre key={blocks.length}><code>{codeLines.join("\n")}</code></pre>);
    codeLines = [];
    inCode = false;
  };

  lines.forEach((line) => {
    const trimmed = line.trim();
    if (inCode) {
      if (/^\x60{3,}\s*$/.test(trimmed)) flushCode();
      else codeLines.push(line);
      return;
    }
    if (!trimmed) { flushParagraph(); flushList(); return; }
    if (/^\x60{3,}(?:[A-Za-z0-9_-]+)?$/.test(trimmed)) { flushParagraph(); flushList(); inCode = true; return; }
    if (/^#{1,4}\s*[*_~]*$/.test(trimmed)) return;
    const heading = trimmed.match(/^(#{1,4})\s*(.+)$/);
    if (heading) {
      flushParagraph(); flushList();
      const level = heading[1].length;
      const Tag = level === 1 ? "h2" : level === 2 ? "h3" : "h4";
      blocks.push(<Tag key={blocks.length}>{renderInlineMarkdown(heading[2].trim())}</Tag>);
      return;
    }
    if (/^(---+|\*\*\*+|___+)$/.test(trimmed)) { flushParagraph(); flushList(); blocks.push(<hr key={blocks.length} />); return; }
    const numbered = trimmed.match(/^(\d+)[.)]\s+(.+)$/);
    const bulleted = trimmed.match(/^[-*•]\s+(.+)$/);
    if (numbered || bulleted) {
      flushParagraph();
      const nextType = numbered ? "ol" : "ul";
      if (listType && listType !== nextType) flushList();
      listType = nextType;
      listItems.push((numbered || bulleted)![numbered ? 2 : 1]);
      return;
    }
    flushList();
    const quote = trimmed.match(/^>\s?(.*)$/);
    if (quote) { flushParagraph(); blocks.push(<blockquote key={blocks.length}>{renderInlineMarkdown(quote[1])}</blockquote>); return; }
    paragraph.push(trimmed);
  });

  flushParagraph();
  flushList();
  flushCode();
  return <div className="moise-markdown">{blocks}</div>;
}
