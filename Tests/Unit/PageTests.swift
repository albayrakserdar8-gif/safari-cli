import XCTest
import WebKit
@testable import safari

final class PageTests: XCTestCase {
    @MainActor
    func testPageHooks() async throws {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600), configuration: config)
        view.loadHTMLString("<button>Test</button><textarea></textarea>", baseURL: URL(string: "https://example.test/"))
        for _ in 0..<100 where view.isLoading { try await Task.sleep(nanoseconds: 20_000_000) }
        _ = try await view.evaluateJavaScript("""
        window.sent = 0;
        XMLHttpRequest.prototype.send = function(){sent++};
        document.hasFocus = () => false;
        \(PageAgent.mainSource);
        \(PageAgent.source);
        """)
        let results = try await view.callAsyncJavaScript("""
        const m = window.__smcpM;
        m.setRoutes([{k:'lag',p:'*',ms:40}]);
        const x = new XMLHttpRequest();
        x.open('GET','https://example.test/abort');x.send();x.abort();
        const y = new XMLHttpRequest();
        y.open('GET','https://example.test/old');y.send();
        y.open('GET','https://example.test/new');y.send();
        let rejected=false;
        try{y.send()}catch(e){rejected=e.name==='InvalidStateError'}
        await new Promise(r=>setTimeout(r,120));
        const light=()=>matchMedia('(prefers-color-scheme: light)').matches, before=light();
        m.setMedia({f:{scheme:before?'dark':'light'},t:10000});
        const changed=light()!==before;
        dispatchEvent(new Event('pagehide'));
        const call=a=>JSON.parse(__smcp.call({h:'',action:'click',token:'one',...a}));
        const bad=call({op:'axInfo',selector:'textarea'});
        const button=document.querySelector('button');
        const info=call({op:'axInfo',selector:'button'});
        call({op:'axEnd',cancel:true,token:'stale'});
        const tagged=button.id==='__smcp_axone';
        button.id='__smcp_axPageOwned';
        call({op:'axEnd',cancel:true});
        return [sent===1,rejected,changed,light()===before,!!bad.e,!document.querySelector('textarea').id,
                !!info.v,tagged,button.id==='__smcp_axPageOwned'];
        """, arguments: [:], in: nil, contentWorld: .page)
        XCTAssertEqual(results as? [Bool], Array(repeating: true, count: 9))
    }
}
