module RouteDocsServoExt

using RouteDocs, Servo

function RouteDocs.routes_from(router::Servo.Router)
    lock(router.lock) do
        return Set{Tuple{String,String}}((String(ep.method), ep.path) for ep in router.endpoints)
    end
end

end
