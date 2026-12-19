package com.ruoyi.ai.plugin.rpa.domain.assistant;

import java.util.List;
import com.fasterxml.jackson.annotation.JsonInclude;

/**
 * 助手下发的前端动作（M1 navigate/highlight，M3 新增 openDialog）。
 *
 * <p>本批动作零入参：刻意不定义 prefill/载荷字段，第二批出现需要上下文的弹窗时再向后兼容扩展。
 */
@JsonInclude(JsonInclude.Include.NON_NULL)
public class AssistantAction
{
    /** 动作类型：navigate / openDialog */
    private String type;
    private String path;
    private String label;
    /** 仅当目标页默认渲染即可见时才下发 */
    private String highlightKey;
    /** 前端执行前复核的按钮权限（openDialog 为打开弹窗所需权限） */
    private List<String> requiresPerm;
    /** 高亮展示时长（毫秒） */
    private Integer durationMs;
    /** 可选：目标页页签语义键（openDialog 场景先切页签） */
    private String tabKey;
    /** openDialog 必填：前端注册表中的弹窗语义键，不含任何选择器 */
    private String dialogKey;
    /** openDialog 恒为 true：前端必须二次确认后才执行 */
    private Boolean confirm;

    public String getType() { return type; }
    public void setType(String type) { this.type = type; }
    public String getPath() { return path; }
    public void setPath(String path) { this.path = path; }
    public String getLabel() { return label; }
    public void setLabel(String label) { this.label = label; }
    public String getHighlightKey() { return highlightKey; }
    public void setHighlightKey(String highlightKey) { this.highlightKey = highlightKey; }
    public List<String> getRequiresPerm() { return requiresPerm; }
    public void setRequiresPerm(List<String> requiresPerm) { this.requiresPerm = requiresPerm; }
    public Integer getDurationMs() { return durationMs; }
    public void setDurationMs(Integer durationMs) { this.durationMs = durationMs; }
    public String getTabKey() { return tabKey; }
    public void setTabKey(String tabKey) { this.tabKey = tabKey; }
    public String getDialogKey() { return dialogKey; }
    public void setDialogKey(String dialogKey) { this.dialogKey = dialogKey; }
    public Boolean getConfirm() { return confirm; }
    public void setConfirm(Boolean confirm) { this.confirm = confirm; }
}
