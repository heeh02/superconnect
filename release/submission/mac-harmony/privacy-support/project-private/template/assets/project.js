(function () {
  "use strict";

  const platformNames = { macos: "macOS", android: "Android", windows: "Windows", harmonyos: "HarmonyOS" };
  const statusLabels = {
    ACTIVE: "执行中",
    ACTIVE_WITH_EXTERNAL_INPUTS: "执行中 · 有外部输入",
    BLOCKED_ON_AUTHORIZATION_COMPOSITION: "授权组合阻断",
    LANE_PENDING: "待收敛",
    IDENTITY_AND_MEDIA_OPEN: "身份与媒体问题",
    CANDIDATE_PENDING: "候选待确认",
    RUNTIME_TARGET_MISSING: "缺少运行目标",
    NOT_EXECUTED_CURRENT: "当前未执行",
    STOPPED_BEFORE_FIRST_FRAME: "首帧前停止",
    HISTORICAL_LIMITED_PASS: "历史受限通过",
    SOURCE_REPORTED: "源码记录",
    PARTIAL_ADOPTION: "部分采用",
    LIMITED_IMPLEMENTATION: "有限实现",
    LOCAL_VERIFIED: "本地验证完成",
    SOURCE_BUILD_ONLY: "源码与构建",
    AWAITING_RERUN: "等待复测",
    OPEN_FAILURE: "问题未关闭",
    NOT_AVAILABLE: "尚未提供",
    MISSING_RUNTIME_INPUT: "缺少运行输入",
    NOT_RELEASED: "尚未发布",
    PUBLISHED_PREVIEW: "预览已发布"
  };

  function node(tag, className, text) {
    const value = document.createElement(tag);
    if (className) value.className = className;
    if (text !== undefined) value.textContent = text;
    return value;
  }

  function tone(status) {
    if (["ACTIVE", "ACTIVE_WITH_EXTERNAL_INPUTS", "LOCAL_VERIFIED"].includes(status)) return "current";
    if (["HISTORICAL_LIMITED_PASS", "PUBLISHED_PREVIEW", "SOURCE_BUILD_ONLY", "SOURCE_REPORTED"].includes(status)) return "history";
    if (["BLOCKED_ON_AUTHORIZATION_COMPOSITION", "STOPPED_BEFORE_FIRST_FRAME", "OPEN_FAILURE", "IDENTITY_AND_MEDIA_OPEN", "RUNTIME_TARGET_MISSING", "MISSING_RUNTIME_INPUT"].includes(status)) return "open";
    return "unknown";
  }

  function badge(status) {
    return node("span", "status " + tone(status), statusLabels[status] || status);
  }

  function renderHeadline(data) {
    const labels = {
      currentStage: "当前阶段",
      historicalSuccessReference: "已验证历史成功参照",
      candidate: "统一候选",
      release: "发布状态",
      dataFreshness: "数据新鲜度"
    };
    const root = document.querySelector("#headline-cards");
    Object.keys(labels).forEach((key) => {
      const card = node("article", "headline-card");
      card.append(node("span", "", labels[key]), node("strong", "", data.headline[key]));
      root.append(card);
    });
    document.querySelector("#freshness").textContent = data.headline.dataFreshness;
    document.querySelector("#as-of").textContent = "截至 " + data.asOfDate;
  }

  function renderStages(data) {
    const root = document.querySelector("#stage-list");
    const groups = [
      ["已完成（限已声明范围）", ["PUBLISHED_PREVIEW"]],
      ["正在推进", ["ACTIVE", "ACTIVE_WITH_EXTERNAL_INPUTS", "LOCAL_VERIFIED"]],
      ["待完成 / 缺少输入", []]
    ];
    groups.forEach(([label, statuses]) => {
      const group = node("section", "stage-group");
      group.append(node("h3", "stage-group-title", label));
      const cards = node("div", "stage-group-cards");
      data.stages.filter((item) => statuses.length ? statuses.includes(item.status) :
        !groups.slice(0, 2).some((entry) => entry[1].includes(item.status))).forEach((item) => {
          const card = node("article", "stage-card");
          const header = node("header");
          header.append(node("h3", "", item.label), badge(item.status));
          card.append(header, node("p", "", item.summary));
          cards.append(card);
        });
      if (cards.children.length) {
        group.append(cards);
        root.append(group);
      }
    });
  }

  function renderPlatforms(data) {
    const root = document.querySelector("#platform-list");
    data.platforms.forEach((item) => {
      const row = node("article", "platform-row");
      if (item.build !== undefined) row.classList.add("platform-v2");
      const name = node("div", "platform-name");
      name.append(node("span", "", "平台"), node("strong", "", platformNames[item.id]), badge(item.status));
      const fields = item.build === undefined ? [["源码", item.source], ["制品", item.artifact], ["安装", item.installed]] :
        [["源码", item.source], ["构建", item.build], ["制品", item.artifact], ["设备证据", item.device]];
      row.append(name);
      fields.forEach(([label, text]) => {
        const cell = node("div", "fact-cell");
        cell.append(node("span", "", label), node("p", "", text));
        row.append(cell);
      });
      const failure = node("div", "fact-cell platform-failure");
      failure.append(node("span", "", "最早停止点 / 下一验证"), node("p", "", item.earliestFailure));
      row.append(failure);
      root.append(row);
    });
  }

  function renderDirections(data) {
    const platforms = ["macos", "android", "windows", "harmonyos"];
    const byPair = new Map(data.directions.map((item) => [item.source + ":" + item.receiver, item]));
    const table = node("table", "direction-table");
    const head = node("thead");
    const headRow = node("tr");
    headRow.append(node("th", "", "发送 ↓ / 接收 →"));
    platforms.forEach((id) => headRow.append(node("th", "", platformNames[id])));
    head.append(headRow);
    const body = node("tbody");
    platforms.forEach((source) => {
      const row = node("tr");
      row.append(node("th", "", platformNames[source]));
      platforms.forEach((receiver) => {
        if (source === receiver) {
          const cell = node("td", "same-platform", "—");
          row.append(cell);
          return;
        }
        const item = byPair.get(source + ":" + receiver);
        const cell = node("td", "direction-cell");
        const details = node("details");
        const summary = node("summary");
        summary.append(badge(item.status), node("strong", "", platformNames[source] + " → " + platformNames[receiver]));
        details.append(summary, node("p", "", item.earliestFailure));
        if (item.historicalResult) details.append(node("p", "historical", item.historicalResult));
        cell.append(details);
        row.append(cell);
      });
      body.append(row);
    });
    table.append(head, body);
    document.querySelector("#direction-matrix").append(table);
  }

  function renderApis(data) {
    const root = document.querySelector("#api-list");
    data.apiConsumers.forEach((item) => {
      const card = node("article", "api-card");
      const identity = node("div", "api-identity");
      identity.append(node("h3", "", item.contract));
      if (item.api) identity.append(node("code", "", item.api));
      card.append(identity, node("p", "", item.consumer + "\n" + item.summary), badge(item.status));
      root.append(card);
    });
  }

  function renderTimeline(data) {
    const root = document.querySelector("#timeline-list");
    data.timeline.forEach((item) => {
      const row = node("li");
      row.append(node("strong", "", item.date), node("p", "", item.result), badge(item.status));
      root.append(row);
    });
  }

  function renderGui(data) {
    const root = document.querySelector("#gui-list");
    const paths = { "actual-gui": "assets/actual-gui.png", "design-gui": "assets/design-gui.png" };
    data.guiComparisons.forEach((item) => {
      const card = node("article", "gui-card");
      const image = node("img");
      image.src = paths[item.asset];
      image.alt = item.label;
      const copy = node("div", "gui-copy");
      copy.append(node("h3", "", item.label), node("p", "", item.summary));
      card.append(image, copy);
      root.append(card);
    });
  }

  function renderEvidence(data) {
    const dependencies = document.querySelector("#dependency-list");
    data.dependencies.forEach((item) => {
      const card = node("article", "dependency-card");
      const header = node("header");
      header.append(node("h3", "", item.label), badge(item.status));
      card.append(header, node("p", "", item.summary + " · Owner: " + item.owner));
      dependencies.append(card);
    });
    const sources = document.querySelector("#source-list");
    data.sources.forEach((item) => {
      const card = node("article", "source-card");
      card.append(
        node("h3", "", item.id),
        node("p", "", item.kind === "git" ? item.path : item.label),
        node("code", "", item.sha256)
      );
      sources.append(card);
    });
  }

  fetch("data/snapshot.json", { cache: "no-store" })
    .then((response) => {
      if (!response.ok) throw new Error("snapshot unavailable");
      return response.json();
    })
    .then((data) => {
      renderHeadline(data);
      renderStages(data);
      renderPlatforms(data);
      renderDirections(data);
      renderApis(data);
      renderTimeline(data);
      renderGui(data);
      renderEvidence(data);
    })
    .catch(() => {
      document.querySelector("#load-error").hidden = false;
    });
}());
